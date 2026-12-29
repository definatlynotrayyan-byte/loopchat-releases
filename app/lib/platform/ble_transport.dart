import 'dart:async';
import 'dart:io';
import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' as ble;
import 'package:flutter/services.dart';
import '../core/reliable_link.dart';
import '../core/identity.dart';
import '../core/transport.dart';

class BleTransport {
  static final serviceId = ble.UUID.fromString(
    '5b67a100-7660-4c38-a26e-696c6f6f7003',
  );
  static final receiveId = ble.UUID.fromString(
    '5b67a101-7660-4c38-a26e-696c6f6f7003',
  );
  static final transmitId = ble.UUID.fromString(
    '5b67a102-7660-4c38-a26e-696c6f6f7003',
  );
  static const _native = MethodChannel('dev.loopchat/capabilities');
  final _peers = StreamController<NearbyPeer>.broadcast();
  final _links = StreamController<PacketLink>.broadcast();
  final _status = StreamController<String>.broadcast();
  final Map<String, ble.Peripheral> _discovered = {};
  final Map<String, ReliablePacketLink> _connections = {};
  final Set<String> _pendingConnections = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  ble.CentralManager? _central;
  ble.PeripheralManager? _peripheral;
  ble.GATTCharacteristic? _rx;
  ble.GATTCharacteristic? _tx;
  ble.GATTService? _service;
  bool _initialized = false;
  bool _advertising = false;
  bool _scanning = false;
  Timer? _scanTimer;
  Timer? _rotateTimer;
  RadioCapabilities capabilities = const RadioCapabilities(
    false,
    false,
    'Bluetooth has not been checked',
  );
  Stream<NearbyPeer> get peers => _peers.stream;
  Stream<PacketLink> get incoming => _links.stream;
  Stream<String> get status => _status.stream;

  Future<void> initialize({bool requestEnable = false}) async {
    if (_initialized) {
      if (Platform.isAndroid && requestEnable) await _requestEnable();
      return;
    }
    _central = ble.CentralManager();
    if (Platform.isAndroid && !await _central!.authorize()) {
      throw StateError('Bluetooth permission was denied');
    }
    if (Platform.isAndroid && requestEnable) await _requestEnable();
    final native = await _native.invokeMapMethod<String, dynamic>('inspect');
    capabilities = RadioCapabilities(
      native?['central'] == true,
      native?['peripheral'] == true,
      native?['detail'] as String? ?? 'Adapter capability check unavailable',
    );
    if (!capabilities.central && !capabilities.peripheral) {
      throw StateError(capabilities.detail);
    }
    _subscriptions.add(
      _central!.stateChanged.listen((event) {
        _status.add('Bluetooth: ${event.state.name}');
        if (event.state != ble.BluetoothLowEnergyState.poweredOn) {
          for (final link in _connections.values.toList()) {
            unawaited(link.close());
          }
        }
      }),
    );
    _subscriptions.add(
      _central!.discovered.listen((event) {
        if (_discovered.length >= 100 &&
            !_discovered.containsKey(event.peripheral.uuid.toString())) {
          return;
        }
        final id = event.peripheral.uuid.toString();
        _discovered[id] = event.peripheral;
        // Device names/addresses are untrusted; show a neutral identifier.
        _peers.add(
          NearbyPeer(
            id,
            'Nearby LoopChat · ${id.substring(id.length - 4)}',
            event.rssi,
          ),
        );
      }),
    );
    _subscriptions.add(
      _central!.characteristicNotified.listen((event) {
        if (event.characteristic.uuid == transmitId) {
          _connections[event.peripheral.uuid.toString()]?.receive(event.value);
        }
      }),
    );
    _subscriptions.add(
      _central!.connectionStateChanged.listen((event) {
        if (event.state == ble.ConnectionState.disconnected) {
          unawaited(_connections[event.peripheral.uuid.toString()]?.close());
        }
      }),
    );
    if (capabilities.peripheral) {
      _peripheral = ble.PeripheralManager();
      _rx = ble.GATTCharacteristic.mutable(
        uuid: receiveId,
        properties: [ble.GATTCharacteristicProperty.write],
        permissions: [ble.GATTCharacteristicPermission.write],
        descriptors: [],
      );
      _tx = ble.GATTCharacteristic.mutable(
        uuid: transmitId,
        properties: [ble.GATTCharacteristicProperty.notify],
        permissions: [],
        descriptors: [],
      );
      _subscriptions.add(
        _peripheral!.characteristicWriteRequested.listen((event) async {
          try {
            if (event.characteristic.uuid != receiveId ||
                event.request.offset != 0 ||
                event.request.value.length > 512) {
              await _peripheral!.respondWriteRequestWithError(
                event.request,
                error: ble.GATTError.invalidPDU,
              );
              return;
            }
            await _peripheral!.respondWriteRequest(event.request);
            _connections[event.central.uuid.toString()]?.receive(
              event.request.value,
            );
          } catch (error) {
            _status.add('Bluetooth write failed: $error');
          }
        }),
      );
      _subscriptions.add(
        _peripheral!.characteristicNotifyStateChanged.listen((event) async {
          if (event.characteristic.uuid != transmitId) return;
          final id = event.central.uuid.toString();
          if (!event.state) {
            await _connections[id]?.close();
            return;
          }
          if (_connections.containsKey(id) ||
              _connections.length + _pendingConnections.length >= 4) {
            return;
          }
          try {
            final limit = await _peripheral!.getMaximumNotifyLength(
              event.central,
            );
            final link = ReliablePacketLink(
              id,
              false,
              limit.clamp(20, 512),
              (bytes) => _peripheral!.notifyCharacteristic(
                event.central,
                _tx!,
                value: bytes,
              ),
              () async {
                _connections.remove(id);
              },
            );
            _connections[id] = link;
            _links.add(link);
          } catch (error) {
            _status.add('Unable to accept BLE connection: $error');
          }
        }),
      );
      if (Platform.isAndroid) {
        _subscriptions.add(
          _peripheral!.connectionStateChanged.listen((event) {
            if (event.state == ble.ConnectionState.disconnected) {
              unawaited(_connections[event.central.uuid.toString()]?.close());
            }
          }),
        );
      }
      try {
        if (Platform.isAndroid && !await _peripheral!.authorize()) {
          throw StateError(
            'Bluetooth advertising permission was denied; this device can still scan',
          );
        }
        _service = ble.GATTService(
          uuid: serviceId,
          isPrimary: true,
          includedServices: [],
          characteristics: [_rx!, _tx!],
        );
        // On Windows addService starts its GattServiceProvider advertising.
        // Register only when discoverability is explicitly enabled.
        if (!Platform.isWindows) {
          await _peripheral!.addService(_service!);
        }
      } catch (error) {
        capabilities = RadioCapabilities(
          capabilities.central,
          false,
          'BLE peripheral unavailable: $error',
        );
        _status.add(capabilities.detail);
      }
    }
    _initialized = true;
    _status.add(
      'Bluetooth ready · central ${capabilities.central ? 'supported' : 'unavailable'} · peripheral ${capabilities.peripheral ? 'supported' : 'unavailable'}',
    );
  }

  Future<void> _requestEnable() async {
    final enabled = await _native.invokeMethod<bool>('ensureEnabled');
    if (enabled != true) {
      throw StateError('Bluetooth is off. Enable it to reach nearby friends.');
    }
  }

  Future<void> discover({
    Duration duration = const Duration(seconds: 30),
  }) async {
    await initialize();
    if (!capabilities.central) {
      throw StateError('This device cannot scan as a BLE central');
    }
    if (_scanning) await _central!.stopDiscovery();
    _discovered.clear();
    _scanning = true;
    await _central!.startDiscovery(serviceUUIDs: [serviceId]);
    _scanTimer?.cancel();
    _scanTimer = Timer(duration, () {
      unawaited(stopDiscovery());
    });
  }

  Future<void> stopDiscovery() async {
    _scanTimer?.cancel();
    if (_scanning) {
      _scanning = false;
      await _central?.stopDiscovery();
    }
  }

  Future<void> setDiscoverable(bool enabled) async {
    await initialize();
    _rotateTimer?.cancel();
    if (_advertising) {
      await _stopAdvertising();
      _advertising = false;
    }
    if (!enabled) return;
    if (!capabilities.peripheral) {
      _status.add(
        'This adapter can scan, but cannot advertise. Open Add Friend on this device and make the other device discoverable.',
      );
      return;
    }
    await _advertise();
    if (Platform.isWindows) {
      return;
    }
    _rotateTimer = Timer.periodic(const Duration(minutes: 2), (_) async {
      try {
        await _peripheral!.stopAdvertising();
        await _advertise();
      } catch (error) {
        _status.add('Advertising stopped: $error');
      }
    });
  }

  Future<void> _advertise() async {
    if (Platform.isWindows) {
      // Windows reserves service UUID advertisement sections for the OS.
      // Its native GATT provider advertises this UUID; the generic publisher
      // rejects it with E_INVALIDARG. removeService stops the provider.
      await _peripheral!.addService(_service!);
      _advertising = true;
      return;
    }
    // Only the common app service and a random short label; no identity key,
    // username, contact list or permanent user ID is advertised.
    await _peripheral!.startAdvertising(
      ble.Advertisement(
        name: Platform.isAndroid ? 'LC-${randomId().substring(0, 4)}' : null,
        serviceUUIDs: [serviceId],
      ),
    );
    _advertising = true;
  }

  Future<void> _stopAdvertising() async {
    if (Platform.isWindows && _service != null) {
      await _peripheral!.removeService(_service!);
    } else {
      await _peripheral?.stopAdvertising();
    }
    _advertising = false;
  }

  Future<PacketLink> connect(String id) async {
    await initialize();
    if (_connections.containsKey(id) || _pendingConnections.contains(id)) {
      throw StateError('Already connected to this device');
    }
    if (_connections.length + _pendingConnections.length >= 4) {
      throw StateError('Connection limit reached');
    }
    final device = _discovered[id];
    if (device == null) throw StateError('Device is no longer discoverable');
    _pendingConnections.add(id);
    try {
      await _central!.connect(device).timeout(const Duration(seconds: 15));
      if (Platform.isAndroid) {
        try {
          await _central!.requestMTU(device, mtu: 247);
        } catch (_) {
          /* Default MTU remains usable. */
        }
      }
      final services = await _central!
          .discoverGATT(device)
          .timeout(const Duration(seconds: 15));
      final service = services.where((s) => s.uuid == serviceId).firstOrNull;
      if (service == null) {
        throw StateError('Device does not expose LoopChat service');
      }
      final rx = service.characteristics
          .where((c) => c.uuid == receiveId)
          .firstOrNull;
      final tx = service.characteristics
          .where((c) => c.uuid == transmitId)
          .firstOrNull;
      if (rx == null ||
          tx == null ||
          !rx.properties.contains(ble.GATTCharacteristicProperty.write) ||
          !tx.properties.contains(ble.GATTCharacteristicProperty.notify)) {
        throw StateError('Incompatible LoopChat service');
      }
      final limit = await _central!.getMaximumWriteLength(
        device,
        type: ble.GATTCharacteristicWriteType.withResponse,
      );
      final link = ReliablePacketLink(
        id,
        true,
        limit.clamp(20, 512),
        (bytes) => _central!.writeCharacteristic(
          device,
          rx,
          value: bytes,
          type: ble.GATTCharacteristicWriteType.withResponse,
        ),
        () async {
          _connections.remove(id);
          await _central!.disconnect(device);
        },
      );
      _connections[id] = link;
      await _central!.setCharacteristicNotifyState(device, tx, state: true);
      return link;
    } catch (_) {
      await _central!.disconnect(device);
      rethrow;
    } finally {
      _pendingConnections.remove(id);
    }
  }

  Future<void> dispose() async {
    _scanTimer?.cancel();
    _rotateTimer?.cancel();
    await stopDiscovery();
    if (_advertising) await _stopAdvertising();
    for (final link in _connections.values.toList()) {
      await link.close();
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _peers.close();
    await _links.close();
    await _status.close();
  }
}
