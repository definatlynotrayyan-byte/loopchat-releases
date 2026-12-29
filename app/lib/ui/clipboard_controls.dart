part of 'loopchat_app.dart';

extension _ClipboardControls on _LoopHomeState {
  Future<void> _cameraPhoto() async {
    final id = _selected;
    if (id == null ||
        c.store.social.permissions[id] == DmPermission.pending ||
        _attachmentCount(id) >= 8) {
      return;
    }
    final photo = await showDialog<MediaAsset>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PhotoCamera(),
    );
    if (photo == null || !mounted) return;
    await inspectImage(photo);
    if (!mounted) return;
    _update(() => _attachments.putIfAbsent(id, () => []).add(photo));
    _composerFocus.requestFocus();
  }

  Future<void> _stickers() async {
    final id = _selected;
    if (id == null) return;
    final asset = await showDialog<MediaAsset>(
      context: context,
      builder: (_) => StickerPicker(controller: c, conversation: id),
    );
    if (asset != null) {
      await _act(() => c.send(id, 'Sticker: ${asset.name}', media: asset));
    }
  }

  Future<void> _poll() async {
    final id = _selected;
    if (id == null) return;
    final draft = await showDialog<PollDraft>(
      context: context,
      builder: (_) => const PollEditor(),
    );
    if (draft != null) {
      await _act(
        () => c.createPoll(
          id,
          draft.question,
          draft.options,
          multiple: draft.multiple,
          closesAt: draft.closesAt,
        ),
      );
    }
  }

  Future<void> _voice() async {
    final id = _selected;
    if (id == null || _attachmentCount(id) >= 8) return;
    final file = await showDialog<FileAttachment>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const VoiceRecorder(),
    );
    if (file != null && mounted) {
      _update(() => _pendingFiles.putIfAbsent(id, () => []).add(file));
    }
  }

  int _attachmentCount(String id) =>
      (_attachments[id]?.length ?? 0) + (_pendingFiles[id]?.length ?? 0);
  Future<void> _stagePaths(List<String> paths, {String? conversation}) async {
    final id = conversation ?? _selected;
    if (id == null || c.store.social.permissions[id] == DmPermission.pending) {
      _snack('Open an approved conversation first.');
      return;
    }
    if (_preparingFiles) {
      _snack('Wait for the current file preparation to finish.');
      return;
    }
    if (_attachmentCount(id) + paths.length > 8) {
      _snack('Stage up to eight attachments in one message batch.');
      return;
    }
    _update(() => _preparingFiles = true);
    try {
      for (final path in paths) {
        final source = File(path);
        if (await FileSystemEntity.type(path, followLinks: true) !=
            FileSystemEntityType.file) {
          throw StateError('Select files, not folders.');
        }
        final extension = path.split('.').last.toLowerCase();
        if (await source.length() <= MediaAsset.maxBytes &&
            {'png', 'jpg', 'jpeg', 'webp', 'gif'}.contains(extension)) {
          final asset = MediaAsset(
            source.uri.pathSegments.last,
            await source.readAsBytes(),
          );
          await inspectImage(asset);
          if (!mounted) return;
          _update(() => _attachments.putIfAbsent(id, () => []).add(asset));
        } else {
          final file = await FileTransfers.stage(source);
          if (!mounted) return;
          _update(() => _pendingFiles.putIfAbsent(id, () => []).add(file));
        }
      }
      if (mounted) _composerFocus.requestFocus();
    } catch (error) {
      if (mounted) _snack(error.toString());
    } finally {
      if (mounted) _update(() => _preparingFiles = false);
    }
  }

  Future<void> _pasteAttachments() async {
    final id = _selected;
    if (id == null ||
        c.store.social.permissions[id] == DmPermission.pending ||
        _pasting) {
      return;
    }
    _pasting = true;
    try {
      final clipboard = await ClipboardSharing.readAttachments();
      if (!mounted || id != _selected) return;
      if (clipboard.paths.isNotEmpty) {
        await _stagePaths(clipboard.paths, conversation: id);
      } else if (clipboard.png != null) {
        if (_attachmentCount(id) >= 8) {
          throw StateError(
            'Stage up to eight attachments in one message batch.',
          );
        }
        final bytes = clipboard.png!;
        if (bytes.length <= MediaAsset.maxBytes) {
          final asset = MediaAsset('Screenshot.png', bytes);
          await inspectImage(asset);
          if (!mounted) return;
          _update(() => _attachments.putIfAbsent(id, () => []).add(asset));
        } else {
          final temporary = await Directory.systemTemp.createTemp(
            'loopchat-paste-',
          );
          try {
            final source = await File(
              '${temporary.path}${Platform.pathSeparator}Screenshot.png',
            ).writeAsBytes(bytes);
            final file = await FileTransfers.stage(source);
            if (mounted) {
              _update(() => _pendingFiles.putIfAbsent(id, () => []).add(file));
            }
          } finally {
            if (!temporary.absolute.path.startsWith(
              '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
            )) {
              throw StateError('Unsafe clipboard cleanup path');
            }
            await temporary.delete(recursive: true);
          }
        }
      } else {
        final clipboardText = await Clipboard.getData(Clipboard.kTextPlain);
        if (mounted && id == _selected && clipboardText?.text != null) {
          _composer.value = ClipboardSharing.pasteText(
            _composer.value,
            clipboardText!.text!,
          );
        }
      }
    } catch (error) {
      if (mounted) _snack(error.toString());
    } finally {
      _pasting = false;
    }
  }

  Widget _filePreviews(String id) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
    child: SizedBox(
      height: 72,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final file in _pendingFiles[id]!)
            Card(
              child: SizedBox(
                width: 220,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child:
                          file.imageCandidate && file.bytes <= 20 * 1024 * 1024
                          ? SizedBox(
                              width: 52,
                              height: 52,
                              child: FileImagePreview(
                                file: file,
                                load: c.imageFilePreview,
                              ),
                            )
                          : Icon(
                              file.audioCandidate
                                  ? Icons.mic_none_rounded
                                  : Icons.insert_drive_file_outlined,
                            ),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.voiceRecording ? 'Voice message' : file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            fileSize(file.bytes),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove ${file.name}',
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () =>
                          _update(() => _pendingFiles[id]!.remove(file)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
