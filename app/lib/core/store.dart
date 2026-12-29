import 'models.dart';
import 'relay_invite.dart';
import 'profile.dart';
import 'social.dart';
import 'color_effect.dart';
import 'gifs.dart';
import 'stickers.dart';

abstract interface class ChatStore {
  StickerLibrary get stickers;
  set stickers(StickerLibrary value);
  GifLibrary get gifs;
  set gifs(GifLibrary value);
  SocialState get social;
  UserProfile get profile;
  set profile(UserProfile value);
  String get privateNote;
  set privateNote(String value);
  int get themeColor;
  set themeColor(int value);
  ColorEffect get themeEffect;
  set themeEffect(ColorEffect value);
  bool get lightMode;
  set lightMode(bool value);
  Map<String, Friend> get friends;
  Set<String> get blocked;
  List<ChatMessage> get messages;
  Map<String, ChatGroup> get groups;
  List<RelayInvite> get relayInvites;
  String get profileName;
  set profileName(String value);
  bool get autoReconnect;
  set autoReconnect(bool value);
  String? get agreementVersion;
  set agreementVersion(String? value);
  int? get agreementAcceptedAt;
  set agreementAcceptedAt(int? value);
  Future<void> save();
}

/// Used only by automated tests, never selected by the distributed application.
class MemoryChatStore implements ChatStore {
  @override
  StickerLibrary stickers = StickerLibrary.empty();
  @override
  GifLibrary gifs = GifLibrary();
  @override
  SocialState social = SocialState();
  @override
  UserProfile profile = UserProfile();
  @override
  String privateNote = '';
  @override
  int themeColor = 0xff69dbbd;
  @override
  ColorEffect themeEffect = const ColorEffect();
  @override
  bool lightMode = false;
  @override
  final Map<String, Friend> friends = {};
  @override
  final Set<String> blocked = {};
  @override
  final List<ChatMessage> messages = [];
  @override
  final Map<String, ChatGroup> groups = {};
  @override
  final List<RelayInvite> relayInvites = [];
  @override
  String profileName = 'LoopChat user';
  @override
  bool autoReconnect = true;
  @override
  String? agreementVersion;
  @override
  int? agreementAcceptedAt;
  @override
  Future<void> save() async {}
}
