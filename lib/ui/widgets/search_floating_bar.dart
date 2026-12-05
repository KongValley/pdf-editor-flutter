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
  bool _showResultsList = false;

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
      } else if (query.isNotEmpty && _textCtrl.text != query && !_focusNode.hasFocus) {
        _textCtrl.text = query;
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
    _debounce = Timer(const Duration(milliseconds: 220), () {
      widget.controller.updateSearchQuery(value);
    });
  }

  String _snippetForMatch(dynamic match) {
    try {
      final full = match.pageText.fullText as String;
      final start = (match.start as int).clamp(0, full.length);
      final end = (match.end as int).clamp(start, full.length);
      final lo = math.max(0, start - 16);
      final hi = math.min(full.length, end + 24);
      final raw = full.substring(lo, hi).replaceAll(RegExp(r'\s+'), ' ').trim();
      return '${lo > 0 ? "…" : ""}$raw${hi < full.length ? "…" : ""}';
    } catch (_) {
      return '第 ${match.pageNumber} 页匹配';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final c = context.appColors;
    final count = ctrl.searchMatchesCount;
    final cur = ctrl.searchCurrentIndex;
    final annotMatches = ctrl.annotationSearchMatches;
    final hasQuery = ctrl.searchQuery.trim().isNotEmpty;
    final hasError = ctrl.searchPatternError != null;
    final totalHits = count + annotMatches.length;
    final noMatch = hasQuery && !hasError && totalHits == 0;
    final counter = !hasQuery
        ? ''
        : hasError
            ? '正则错'
            : noMatch
                ? '无匹配'
                : count > 0
                    ? '${(cur < 0 ? 0 : cur) + 1}/$count${annotMatches.isNotEmpty ? "+${annotMatches.length}注" : ""}'
                    : '${annotMatches.length} 条批注';

    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveMax = constraints.hasBoundedWidth
            ? math.min(widget.maxWidth, constraints.maxWidth)
            : widget.maxWidth;
        final width = effectiveMax.clamp(220.0, widget.maxWidth);
        final textMatches = ctrl.textSearcher.matches;

        return Material(
          elevation: _showResultsList ? 6 : 0,
          shadowColor: Colors.black.withValues(alpha: 0.18),
          color: c.elevatedBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.panelRadius),
            side: BorderSide(color: c.border),
          ),
          child: Container(
            width: width,
            padding: const EdgeInsets.fromLTRB(10, 4, 8, 5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.search_rounded, size: 17, color: c.mutedText),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: _textCtrl,
                        focusNode: _focusNode,
                        style: const TextStyle(fontSize: AppTypography.body),
                        decoration: InputDecoration(
                          hintText: ctrl.searchRegex
                              ? '输入正则表达式…'
                              : '搜索文档与批注…',
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 4),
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
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: (noMatch || hasError)
                              ? const Color(0x1FD97706)
                              : c.subtleFill,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          counter,
                          style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: (noMatch || hasError)
                                ? AppTheme.warning
                                : c.mutedText,
                            fontWeight: (noMatch || hasError)
                                ? FontWeight.w600
                                : FontWeight.w500,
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
                const SizedBox(height: 2),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _SearchModePill(
                      label: 'Aa',
                      tooltip: '区分大小写',
                      active: ctrl.searchCaseSensitive,
                      onTap: () => ctrl.setSearchOptions(
                        caseSensitive: !ctrl.searchCaseSensitive,
                      ),
                    ),
                    _SearchModePill(
                      label: '全词',
                      tooltip: '全词匹配',
                      active: ctrl.searchWholeWord,
                      onTap: () => ctrl.setSearchOptions(
                        wholeWord: !ctrl.searchWholeWord,
                        regex: ctrl.searchWholeWord ? null : false,
                      ),
                    ),
                    _SearchModePill(
                      label: '.*',
                      tooltip: '正则表达式',
                      active: ctrl.searchRegex,
                      onTap: () => ctrl.setSearchOptions(
                        regex: !ctrl.searchRegex,
                      ),
                    ),
                    _SearchModePill(
                      label: '批注',
                      tooltip: '同时搜索批注与便签内容',
                      active: ctrl.searchInAnnotations,
                      onTap: () => ctrl.setSearchOptions(
                        inAnnotations: !ctrl.searchInAnnotations,
                      ),
                    ),
                    _SearchModePill(
                      label: _showResultsList
                          ? '收起列表'
                          : '结果列表 ($totalHits)',
                      tooltip: '展开或收起全部搜索结果列表',
                      active: _showResultsList,
                      onTap: () => setState(
                        () => _showResultsList = !_showResultsList,
                      ),
                    ),
                  ],
                ),
                if (hasError)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      ctrl.searchPatternError!,
                      style: const TextStyle(
                        fontSize: AppTypography.caption,
                        color: AppTheme.danger,
                      ),
                    ),
                  ),
                if (_showResultsList && hasQuery && !hasError) ...[
                  const Divider(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: totalHits == 0
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                              child: Text(
                                '没有找到匹配的文档正文或批注',
                                style: TextStyle(
                                  fontSize: AppTypography.caption,
                                  color: c.mutedText,
                                ),
                              ),
                            ),
                          )
                        : ListView(
                            shrinkWrap: true,
                            padding: EdgeInsets.zero,
                            children: [
                              for (final ann in annotMatches)
                                DesktopHoverContainer(
                                  onTap: () {
                                    ctrl.jumpToPage(ann.page + 1);
                                    ctrl.selectAnnotation(ann.id);
                                  },
                                  borderRadius: 6,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 5,
                                  ),
                                  hoverColor: c.hoverFill,
                                  hoverBorderColor: c.hoverBorder,
                                  builder: (context, hovered, _) => Row(
                                    children: [
                                      Icon(
                                        Icons.sticky_note_2_outlined,
                                        size: 13,
                                        color: c.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '[${ann.kind.label}] ${ann.summary}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: AppTypography.caption,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'P${ann.page + 1}',
                                        style: TextStyle(
                                          fontSize: AppTypography.caption,
                                          color: c.mutedText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              for (var i = 0; i < textMatches.length; i++)
                                DesktopHoverContainer(
                                  active: i == cur,
                                  onTap: () => ctrl.goToTextSearchMatch(i),
                                  borderRadius: 6,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 5,
                                  ),
                                  activeColor: c.accentSoft,
                                  hoverColor: c.hoverFill,
                                  hoverBorderColor: c.hoverBorder,
                                  builder: (context, hovered, _) => Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _snippetForMatch(textMatches[i]),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: AppTypography.caption,
                                            fontWeight: i == cur
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                            color: i == cur
                                                ? c.accent
                                                : Theme.of(context)
                                                    .colorScheme
                                                    .onSurface,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'P${textMatches[i].pageNumber}',
                                        style: TextStyle(
                                          fontSize: AppTypography.caption,
                                          color: c.mutedText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SearchModePill extends StatelessWidget {
  const _SearchModePill({
    required this.label,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return DesktopHoverContainer(
      tooltip: tooltip,
      active: active,
      onTap: onTap,
      borderRadius: 5,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      baseColor: c.subtleFill,
      borderColor: c.border,
      activeColor: c.accentSoft,
      activeBorderColor: c.accent.withValues(alpha: 0.45),
      hoverColor: c.hoverFill,
      hoverBorderColor: c.hoverBorder,
      builder: (context, hovered, _) => Text(
        label,
        style: TextStyle(
          fontSize: AppTypography.caption,
          fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          color: (active || hovered) ? c.accent : c.mutedText,
        ),
      ),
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
