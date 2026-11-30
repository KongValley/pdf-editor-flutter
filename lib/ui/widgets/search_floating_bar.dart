import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../state/editor_controller.dart';
import '../theme/app_theme.dart';
import 'hover_feedback.dart';

class SearchFloatingBar extends StatefulWidget {
  const SearchFloatingBar({
    super.key,
    required this.controller,
    this.maxWidth = 340,
  });

  final EditorController controller;
  final double maxWidth;

  @override
  State<SearchFloatingBar> createState() => _SearchFloatingBarState();
}

class _SearchFloatingBarState extends State<SearchFloatingBar> {
  final TextEditingController _textCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  int _lastFocusSeq = 0;
  String _lastControllerQuery = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncFromController);
    _textCtrl.text = widget.controller.searchQuery;
    _lastControllerQuery = widget.controller.searchQuery;
    _lastFocusSeq = widget.controller.searchFocusSeq;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusAndSelectAll();
    });
  }

  @override
  void didUpdateWidget(covariant SearchFloatingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
      _lastControllerQuery = widget.controller.searchQuery;
      _lastFocusSeq = widget.controller.searchFocusSeq;
      _syncFromController();
    }
  }

  void _focusAndSelectAll() {
    _focusNode.requestFocus();
    _selectAll();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focusNode.hasFocus) {
        _selectAll();
      }
    });
  }

  void _selectAll() {
    _textCtrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _textCtrl.text.length,
    );
  }

  void _syncFromController() {
    final query = widget.controller.searchQuery;
    if (query != _lastControllerQuery) {
      _lastControllerQuery = query;
      if (query.isEmpty && _textCtrl.text.isNotEmpty) {
        _debounce?.cancel();
        _textCtrl.clear();
      }
    }
    if (widget.controller.searchFocusSeq != _lastFocusSeq) {
      _lastFocusSeq = widget.controller.searchFocusSeq;
      _focusAndSelectAll();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _debounce?.cancel();
    _textCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      widget.controller.updateSearchQuery(value);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final c = context.appColors;
    final count = ctrl.searchMatchesCount;
    final cur = ctrl.searchCurrentIndex;
    final hasQuery = ctrl.searchQuery.trim().isNotEmpty;
    final noMatch = hasQuery && count == 0;
    final counter = !hasQuery
        ? ''
        : noMatch
            ? '无匹配'
            : '${(cur < 0 ? 0 : cur) + 1} / $count';

    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveMax = constraints.hasBoundedWidth
            ? math.min(widget.maxWidth, constraints.maxWidth)
            : widget.maxWidth;
        final width = effectiveMax.clamp(220.0, widget.maxWidth);
        return Material(
          elevation: 0,
          shadowColor: Colors.black.withValues(alpha: 0.16),
          color: c.elevatedBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.panelRadius),
            side: BorderSide(color: c.border),
          ),
          child: Container(
            width: width,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 17, color: c.mutedText),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _textCtrl,
                    focusNode: _focusNode,
                    style: const TextStyle(fontSize: AppTypography.body),
                    decoration: const InputDecoration(
                      hintText: '搜索文档文本…',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(vertical: 4),
                    ),
                    onChanged: _onChanged,
                    onSubmitted: (_) {
                      _debounce?.cancel();
                      if (ctrl.searchQuery != _textCtrl.text) {
                        ctrl.updateSearchQuery(_textCtrl.text);
                      } else {
                        ctrl.nextSearchMatch();
                      }
                    },
                  ),
                ),
                if (counter.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: noMatch
                          ? const Color(0x1FD97706)
                          : c.subtleFill,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      counter,
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: noMatch ? AppTheme.warning : c.mutedText,
                        fontWeight: noMatch ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                _SearchIconBtn(
                  icon: Icons.keyboard_arrow_up_rounded,
                  tooltip: '上一条 (Shift+F3)',
                  enabled: count > 0,
                  onTap: ctrl.prevSearchMatch,
                ),
                const SizedBox(width: 2),
                _SearchIconBtn(
                  icon: Icons.keyboard_arrow_down_rounded,
                  tooltip: '下一条 (F3)',
                  enabled: count > 0,
                  onTap: ctrl.nextSearchMatch,
                ),
                const SizedBox(width: 2),
                _SearchIconBtn(
                  icon: Icons.close_rounded,
                  iconSize: 16,
                  tooltip: '关闭 (Esc)',
                  enabled: true,
                  onTap: ctrl.toggleSearch,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SearchIconBtn extends StatelessWidget {
  const _SearchIconBtn({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
    this.iconSize = 18,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return DesktopHoverContainer(
      tooltip: tooltip,
      semanticLabel: tooltip,
      enabled: enabled,
      onTap: enabled ? onTap : null,
      width: 28,
      height: 28,
      borderRadius: 6,
      hoverColor: c.hoverFill,
      hoverBorderColor: c.hoverBorder,
      pressedColor: c.accentSoft,
      builder: (context, hovered, _) => Center(
        child: Icon(
          icon,
          size: iconSize,
          color: !enabled
              ? c.mutedText.withValues(alpha: 0.35)
              : hovered
                  ? c.accent
                  : c.mutedText,
        ),
      ),
    );
  }
}
