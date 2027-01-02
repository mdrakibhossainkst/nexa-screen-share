import 'dart:async';

import 'package:auto_size_text_field/auto_size_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/connection_page_title.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import 'home_page.dart';

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget implements PageShape {
  ConnectionPage({Key? key, required this.appBarActions}) : super(key: key);

  @override
  final icon = const Icon(Icons.connected_tv);

  @override
  final title = translate("Connection");

  @override
  final List<Widget> appBarActions;

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage> {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();
  final RxBool _idEmpty = true.obs;

  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  StreamSubscription? _uniLinksSubscription;

  // Own device ID / one-time password shown on the card at the top, so the
  // user can read and share them without opening the Share screen tab.
  Timer? _myInfoTimer;
  String _myId = '';
  String _myPassword = '';

  // https://github.com/flutter/flutter/issues/157244
  Iterable<Peer> _autocompleteOpts = [];

  _ConnectionPageState() {
    if (!isWeb) _uniLinksSubscription = listenUniLinks();
    _idController.addListener(() {
      _idEmpty.value = _idController.text.isEmpty;
    });
    Get.put<IDTextEditingController>(_idController);
  }

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    _refreshMyInfo();
    _myInfoTimer = Timer.periodic(
        const Duration(seconds: 2), (_) => _refreshMyInfo());
  }

  Future<void> _refreshMyInfo() async {
    if (isWeb || bind.isOutgoingOnly()) return;
    final id = await bind.mainGetMyId();
    final password = await bind.mainGetTemporaryPassword();
    if (!mounted) return;
    if (id != _myId || password != _myPassword) {
      setState(() {
        _myId = id;
        _myPassword = password;
      });
    }
  }

  void _copyMyInfo(String value) {
    if (value.trim().isEmpty || value.trim() == '-') return;
    Clipboard.setData(ClipboardData(text: value.trim()));
    showToast(translate('Copied'));
  }

  void _openShareScreenTab() async {
    // Android tabs: Connection, Chat, Share screen, Settings.
    final bar = navigationBarKey.currentWidget;
    if (bar is BottomNavigationBar) {
      bar.onTap?.call(2);
    }
    // One tap must make this phone reachable: start the screen-share
    // service (asks for the screen-capture permission) so a desktop can
    // connect with the ID/password above and see the full phone screen.
    // If the service already runs but input control is off, guide the
    // user to enable it so the desktop can also control this phone.
    await Future.delayed(const Duration(milliseconds: 350));
    // One tap: service (screen capture + audio) and then Input
    // Control (Accessibility) if it is still off.
    await gFFI.serverModel.startShareWithInput();
  }

  @override
  Widget build(BuildContext context) {
    Provider.of<FfiModel>(context);
    return CustomScrollView(
      slivers: [
        SliverList(
            delegate: SliverChildListDelegate([
          if (!bind.isCustomClient() && !isIOS)
            Obx(() => _buildUpdateUI(stateGlobal.updateUrl.value)),
          if (!isWeb && !bind.isOutgoingOnly()) _buildMyDeviceCard(),
          _buildRemoteIDTextField(),
        ])),
        SliverFillRemaining(
          hasScrollBody: true,
          child: PeerTabPage(),
        )
      ],
    ).marginOnly(top: 2, left: 10, right: 10);
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect() {
    var id = _idController.id;
    connect(context, id);
  }

  void onFocusChanged() {
    _idEmpty.value = _idEditingController.text.isEmpty;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }

      final textLength = _idEditingController.value.text.length;
      // Select all to facilitate removing text, just following the behavior of address input of chrome.
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  /// Design 3 (soft mint + white, pill) card with this device's own ID and
  /// one-time password, mirroring the desktop ID board.
  Widget _buildMyDeviceCard() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final titleColor = Theme.of(context).textTheme.titleLarge?.color;
    final subColor = titleColor?.withOpacity(0.55);
    final chipColor = isDark ? const Color(0xFF1E4238) : Colors.white;
    return Align(
      alignment: Alignment.topCenter,
      child: Container(
        constraints: kMobilePageConstraints,
        margin: const EdgeInsets.only(top: 8, bottom: 4),
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        decoration: BoxDecoration(
          color: MyTheme.skyCard(context),
          borderRadius: BorderRadius.circular(28),
        ),
        child: ChangeNotifierProvider<ServerModel>.value(
          value: gFFI.serverModel,
          child: Consumer<ServerModel>(
            builder: (context, serverModel, child) {
              final running = serverModel.isStart;
              // Ready only when screen capture is actually running;
              // a started service without media permission is not ready.
              final ready = running &&
                  serverModel.mediaOk &&
                  serverModel.connectStatus == 1;
              final statusColor = !running
                  ? Colors.redAccent
                  : ready
                      ? const Color(0xFF22A06B)
                      : Colors.orange;
              final statusText = !running
                  ? translate('Service is not running')
                  : ready
                      ? translate('Ready')
                      : !serverModel.mediaOk ||
                              serverModel.connectStatus == -1
                          ? translate('not_ready_status')
                          : translate('connecting_status');
              final showOneTime = serverModel.approveMode != 'click' &&
                  serverModel.verificationMethod != kUsePermanentPassword;
              final idText =
                  _myId.isEmpty ? translate('Generating ...') : formatID(_myId);
              final passwordText = !showOneTime
                  ? '-'
                  : _myPassword.isEmpty
                      ? translate('Generating ...')
                      : _myPassword;
              Widget roundButton(IconData icon, String tip, VoidCallback? fn) {
                return Tooltip(
                  message: tip,
                  child: Material(
                    color: chipColor,
                    shape: const CircleBorder(),
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(icon, size: 20, color: MyTheme.accent),
                      onPressed: fn,
                    ),
                  ),
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: const BoxDecoration(
                          color: MyTheme.accent,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.mobile_screen_share,
                            color: Colors.white, size: 20),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          translate('Your Device'),
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: titleColor),
                        ),
                      ),
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            color: statusColor, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          statusText,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: subColor),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(translate('ID'),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: subColor)),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          idText,
                          style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.2,
                              color: titleColor),
                        ),
                      ),
                      roundButton(Icons.copy_outlined, translate('Copy'),
                          () => _copyMyInfo(_myId)),
                    ],
                  ),
                  Divider(
                      height: 22,
                      thickness: 1,
                      color: (isDark ? Colors.white : MyTheme.accent)
                          .withOpacity(0.18)),
                  Text(translate('One-time Password'),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: subColor)),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          passwordText,
                          style: TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.5,
                              color: MyTheme.accent),
                        ),
                      ),
                      if (showOneTime)
                        roundButton(
                            Icons.refresh, translate('Refresh Password'),
                            () async {
                          await bind.mainUpdateTemporaryPassword();
                          await _refreshMyInfo();
                        }),
                      const SizedBox(width: 8),
                      roundButton(Icons.copy_outlined, translate('Copy'),
                          () => _copyMyInfo(passwordText)),
                    ],
                  ),
                  if (isAndroid) ...[
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: MyTheme.accent,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(MyTheme.pillRadius)),
                        ),
                        icon: const Icon(Icons.mobile_screen_share),
                        label: Text(translate('Share screen'),
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                        onPressed: _openShareScreenTab,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// UI for software update.
  /// If _updateUrl] is not empty, shows a button to update the software.
  Widget _buildUpdateUI(String updateUrl) {
    return updateUrl.isEmpty
        ? const SizedBox(height: 0)
        : InkWell(
            onTap: () async {
              final url = 'https://nexascreenshare.pages.dev/';
              // https://pub.dev/packages/url_launcher#configuration
              // https://developer.android.com/training/package-visibility/use-cases#open-urls-custom-tabs
              //
              // `await launchUrl(Uri.parse(url))` can also run if skip
              // 1. The following check
              // 2. `<action android:name="android.support.customtabs.action.CustomTabsService" />` in AndroidManifest.xml
              //
              // But it is better to add the check.
              await launchUrl(Uri.parse(url));
            },
            child: Container(
                alignment: AlignmentDirectional.center,
                width: double.infinity,
                color: MyTheme.accent,
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(translate('Download new version'),
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold))));
  }

  /// UI for the remote ID TextField.
  /// Search for a peer and connect to it if the id exists.
  Widget _buildRemoteIDTextField() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final w = SizedBox(
      height: 88,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Ink(
          decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: const BorderRadius.all(Radius.circular(36)),
            border: Border.all(
                color: isDark
                    ? const Color(0xFF2A4A44)
                    : MyTheme.mintBorder,
                width: 1.5),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Container(
                  padding: const EdgeInsets.only(left: 16, right: 16),
                  child: RawAutocomplete<Peer>(
                    optionsBuilder: (TextEditingValue textEditingValue) {
                      if (textEditingValue.text == '') {
                        _autocompleteOpts = const Iterable<Peer>.empty();
                      } else if (_allPeersLoader.peers.isEmpty &&
                          !_allPeersLoader.isPeersLoaded) {
                        Peer emptyPeer = Peer(
                          id: '',
                          username: '',
                          hostname: '',
                          alias: '',
                          platform: '',
                          tags: [],
                          hash: '',
                          password: '',
                          forceAlwaysRelay: false,
                          rdpPort: '',
                          rdpUsername: '',
                          loginName: '',
                          device_group_name: '',
                          note: '',
                        );
                        _autocompleteOpts = [emptyPeer];
                      } else {
                        String textWithoutSpaces =
                            textEditingValue.text.replaceAll(" ", "");
                        if (int.tryParse(textWithoutSpaces) != null) {
                          textEditingValue = TextEditingValue(
                            text: textWithoutSpaces,
                            selection: textEditingValue.selection,
                          );
                        }
                        String textToFind = textEditingValue.text.toLowerCase();

                        _autocompleteOpts = _allPeersLoader.peers
                            .where((peer) =>
                                peer.id.toLowerCase().contains(textToFind) ||
                                peer.username
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.hostname
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.alias.toLowerCase().contains(textToFind))
                            .toList();
                        _allPeersLoader.queryOnlines(_autocompleteOpts);
                      }
                      return _autocompleteOpts;
                    },
                    focusNode: _idFocusNode,
                    textEditingController: _idEditingController,
                    fieldViewBuilder: (BuildContext context,
                        TextEditingController fieldTextEditingController,
                        FocusNode fieldFocusNode,
                        VoidCallback onFieldSubmitted) {
                      updateTextAndPreserveSelection(
                          fieldTextEditingController, _idController.text);
                      return AutoSizeTextField(
                        controller: fieldTextEditingController,
                        focusNode: fieldFocusNode,
                        minFontSize: 18,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        // keyboardType: TextInputType.number,
                        onChanged: (String text) {
                          _idController.id = text;
                        },
                        style: const TextStyle(
                          fontFamily: 'WorkSans',
                          fontWeight: FontWeight.bold,
                          fontSize: 30,
                          color: MyTheme.idColor,
                        ),
                        decoration: InputDecoration(
                          labelText: translate('Remote ID'),
                          // hintText: 'Enter your remote ID',
                          border: InputBorder.none,
                          helperStyle: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: MyTheme.darkGray,
                          ),
                          labelStyle: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                            letterSpacing: 0.2,
                            color: MyTheme.darkGray,
                          ),
                        ),
                        inputFormatters: [IDTextInputFormatter()],
                        onSubmitted: (_) {
                          onConnect();
                        },
                      );
                    },
                    onSelected: (option) {
                      setState(() {
                        _idController.id = option.id;
                        FocusScope.of(context).unfocus();
                      });
                    },
                    optionsViewBuilder: (BuildContext context,
                        AutocompleteOnSelected<Peer> onSelected,
                        Iterable<Peer> options) {
                      options = _autocompleteOpts;
                      double maxHeight = options.length * 50;
                      if (options.length == 1) {
                        maxHeight = 52;
                      } else if (options.length == 3) {
                        maxHeight = 146;
                      } else if (options.length == 4) {
                        maxHeight = 193;
                      }
                      maxHeight = maxHeight.clamp(0, 200);
                      return Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.3),
                                    blurRadius: 5,
                                    spreadRadius: 1,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                  borderRadius: BorderRadius.circular(20),
                                  child: Material(
                                      elevation: 4,
                                      child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxHeight: maxHeight,
                                            maxWidth: 320,
                                          ),
                                          child: _allPeersLoader
                                                      .peers.isEmpty &&
                                                  !_allPeersLoader.isPeersLoaded
                                              ? Container(
                                                  height: 80,
                                                  child: Center(
                                                      child:
                                                          CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  )))
                                              : ListView(
                                                  padding:
                                                      EdgeInsets.only(top: 5),
                                                  children: options
                                                      .map((peer) =>
                                                          AutocompletePeerTile(
                                                              onSelect: () =>
                                                                  onSelected(
                                                                      peer),
                                                              peer: peer))
                                                      .toList(),
                                                ))))));
                    },
                  ),
                ),
              ),
              Obx(() => Offstage(
                    offstage: _idEmpty.value,
                    child: IconButton(
                        onPressed: () {
                          setState(() {
                            _idController.clear();
                          });
                        },
                        icon: Icon(Icons.clear, color: MyTheme.darkGray)),
                  )),
            ],
          ),
        ),
      ),
    );
    final connectButton = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Obx(() => SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: MyTheme.accent,
                foregroundColor: Colors.white,
                disabledBackgroundColor: MyTheme.accent.withOpacity(0.35),
                disabledForegroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(MyTheme.pillRadius)),
              ),
              icon: const Icon(Icons.connected_tv, size: 24),
              label: Text(translate('Connect'),
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
              onPressed: _idEmpty.value ? null : onConnect,
            ),
          )),
    );
    // File transfer / camera / terminal were only reachable from a recent
    // device's menu; show them directly under Connect as well.
    Widget quickAction(IconData icon, String label, VoidCallback fn) {
      return Expanded(
        child: Obx(() => OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: MyTheme.accent,
                backgroundColor: Theme.of(context).cardColor,
                side: BorderSide(color: MyTheme.accent.withOpacity(0.35)),
                padding: const EdgeInsets.symmetric(vertical: 10),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(MyTheme.pillRadius)),
              ),
              icon: Icon(icon, size: 18),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
              onPressed: _idEmpty.value ? null : fn,
            )),
      );
    }

    final quickActions = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        children: [
          quickAction(Icons.folder_outlined, translate('Transfer file'),
              () => connect(context, _idController.id, isFileTransfer: true)),
          if (!isViewCameraMenuHidden()) ...[
            const SizedBox(width: 8),
            quickAction(Icons.videocam_outlined, translate('View camera'),
                () => connect(context, _idController.id, isViewCamera: true)),
          ],
          if (!isTerminalMenuHidden()) ...[
            const SizedBox(width: 8),
            quickAction(Icons.terminal, translate('Terminal'),
                () => connect(context, _idController.id, isTerminal: true)),
          ],
        ],
      ),
    );
    final child = Column(children: [
      if (isWebDesktop)
        getConnectionPageTitle(context, true)
            .marginOnly(bottom: 10, top: 15, left: 12),
      w,
      connectButton.marginOnly(bottom: 8),
      quickActions.marginOnly(bottom: 8),
    ]);
    return Align(
        alignment: Alignment.topCenter,
        child: Container(constraints: kMobilePageConstraints, child: child));
  }

  @override
  void dispose() {
    _myInfoTimer?.cancel();
    _uniLinksSubscription?.cancel();
    _idController.dispose();
    _idFocusNode.removeListener(onFocusChanged);
    _allPeersLoader.clear();
    _idFocusNode.dispose();
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }
}
