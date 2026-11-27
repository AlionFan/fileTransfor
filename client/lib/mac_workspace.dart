part of 'main.dart';

ThemeData _macTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final palette =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff535fc6),
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.neutral,
      ).copyWith(
        primary: dark ? const Color(0xffafb5ff) : const Color(0xff4d59be),
        onPrimary: dark ? const Color(0xff171f56) : Colors.white,
        surface: dark ? const Color(0xff212229) : const Color(0xfffdfdff),
        surfaceContainerLow: dark
            ? const Color(0xff272831)
            : const Color(0xfff4f5fa),
        surfaceContainer: dark
            ? const Color(0xff2b2d38)
            : const Color(0xffeff0f7),
        outlineVariant: dark
            ? const Color(0xff40414d)
            : const Color(0xffe1e3ed),
      );
  return ThemeData(
    colorScheme: palette,
    scaffoldBackgroundColor: palette.surface,
    visualDensity: VisualDensity.compact,
    dividerTheme: DividerThemeData(color: palette.outlineVariant, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: palette.outlineVariant),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    ),
    cardTheme: CardThemeData(
      color: palette.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.outlineVariant),
      ),
    ),
  );
}

Widget _macMark(BuildContext context, {double size = 35}) {
  final accent = Theme.of(context).colorScheme.primary;
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(size * 0.29),
    ),
    child: Icon(Icons.move_to_inbox_outlined, size: size * 0.53, color: accent),
  );
}

extension _MacWorkspace on _RelayHomeState {
  Widget macWindow() => Scaffold(
    body: !relay.ready
        ? const Center(child: CircularProgressIndicator())
        : !relay.signedIn
        ? loginForm()
        : LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 680;
              return Row(
                children: [
                  if (wide) ...[
                    SizedBox(width: 176, child: _macSidebar()),
                    const VerticalDivider(width: 1),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _macToolbar(compact: !wide),
                        const Divider(),
                        if (!wide)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                            child: Row(
                              children: [
                                Expanded(child: _macDestination(false)),
                                const SizedBox(width: 8),
                                Expanded(child: _macDestination(true)),
                              ],
                            ),
                          ),
                        if (relay.transferring) _macTransfer(),
                        Expanded(
                          child: showMacClipboard
                              ? _macClipboard()
                              : _macFiles(),
                        ),
                        if (!wide) _macConnection(compact: true),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
  );

  bool get _macTransferDisabled => busy || relay.transferring;

  Widget _macSidebar() {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 15, 13, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _macMark(context),
                const SizedBox(width: 9),
                const Expanded(
                  child: Text(
                    'FileRelay',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 23),
            _macDestination(false),
            const SizedBox(height: 4),
            _macDestination(true),
            const Spacer(),
            _macConnection(compact: false),
          ],
        ),
      ),
    );
  }

  Widget _macDestination(bool clipboard) {
    final colors = Theme.of(context).colorScheme;
    final selected = showMacClipboard == clipboard;
    final label = clipboard ? '剪贴板' : '文件';
    return Semantics(
      selected: selected,
      child: TextButton.icon(
        onPressed: () => updateMacDestination(clipboard),
        icon: Icon(
          clipboard ? Icons.content_paste_outlined : Icons.folder_outlined,
          size: 16,
        ),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: selected ? colors.primary : colors.onSurfaceVariant,
          backgroundColor: selected
              ? colors.primary.withValues(alpha: 0.11)
              : null,
          alignment: Alignment.centerLeft,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  Widget _macToolbar({required bool compact}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          if (compact) ...[
            _macMark(context, size: 27),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              compact ? 'FileRelay' : (showMacClipboard ? '剪贴板' : '文件'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: '立即同步',
            onPressed: busy ? null : relay.sync,
            icon: const Icon(Icons.sync, size: 18),
          ),
          IconButton(
            tooltip: '打开 HuB',
            onPressed: busy
                ? null
                : () => action(() async {
                    await desktopHub?.show();
                  }),
            icon: const Icon(Icons.space_dashboard_outlined, size: 18),
          ),
          IconButton(
            tooltip: '退出登录',
            onPressed: _macTransferDisabled ? null : () => action(relay.logout),
            icon: const Icon(Icons.logout, size: 18),
          ),
          const SizedBox(width: 6),
          FilledButton.icon(
            onPressed: _macTransferDisabled ? null : () => action(upload),
            icon: const Icon(Icons.add, size: 17),
            label: const Text('上传文件'),
          ),
        ],
      ),
    );
  }

  Widget _macConnection({required bool compact}) {
    final colors = Theme.of(context).colorScheme;
    final description = relay.online ? '已连接' : '连接中断';
    final indicator = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.circle,
          size: 7,
          color: relay.online ? Colors.green : Colors.orange,
        ),
        const SizedBox(width: 6),
        Text(
          description,
          style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
        ),
      ],
    );
    final device = Text(
      relay.device,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
    );
    return Tooltip(
      message: '${relay.device}\n${relay.baseUrl}\n${relay.status}',
      child: Padding(
        padding: EdgeInsets.fromLTRB(compact ? 16 : 3, 8, 3, 11),
        child: compact
            ? Row(
                children: [
                  indicator,
                  const SizedBox(width: 10),
                  Expanded(child: device),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [indicator, const SizedBox(height: 4), device],
              ),
      ),
    );
  }

  Widget _macTransfer() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(relay.transferLabel, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 5),
        LinearProgressIndicator(value: relay.progress?.clamp(0, 1)),
      ],
    ),
  );

  Widget _macClipboard() =>
      ListView(padding: const EdgeInsets.all(18), children: [clipboardPanel()]);

  Widget _macFiles() {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
            child: Row(
              children: [
                Text(
                  '${relay.files.length} 个文件',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  '服务器保留 24 小时',
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: relay.files.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _macMark(context, size: 50),
                        const SizedBox(height: 10),
                        const Text(
                          '暂无文件',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '上传文件，或拖入屏幕顶部的 HuB',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: relay.files.length,
                    itemBuilder: (context, index) =>
                        _macFileRow(relay.files[index], index),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _macFileRow(RelayFile file, int index) {
    final colors = Theme.of(context).colorScheme;
    final extension = file.name.split('.').last.toLowerCase();
    final icon = switch (extension) {
      'png' ||
      'jpg' ||
      'jpeg' ||
      'heic' ||
      'gif' ||
      'webp' => Icons.image_outlined,
      'pdf' => Icons.picture_as_pdf_outlined,
      'zip' || 'gz' || 'rar' || '7z' => Icons.archive_outlined,
      _ => Icons.description_outlined,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: index.isEven ? colors.surfaceContainerLow : null,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: Row(
          children: [
            Container(
              width: 31,
              height: 32,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 17, color: colors.primary),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Tooltip(
                message: '${file.name}\n${expiryLabel(file.expires)}',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${sizeLabel(file.size)} · ${file.device} · ${expiryLabel(file.expires)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '下载 ${file.name}',
              onPressed: _macTransferDisabled
                  ? null
                  : () => action(() => download(file)),
              icon: const Icon(Icons.download_outlined, size: 18),
            ),
            IconButton(
              tooltip: '删除 ${file.name}',
              onPressed: _macTransferDisabled
                  ? null
                  : () => action(() => deleteFile(file)),
              icon: const Icon(Icons.delete_outline, size: 17),
            ),
          ],
        ),
      ),
    );
  }
}
