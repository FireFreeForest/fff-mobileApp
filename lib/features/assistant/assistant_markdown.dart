import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';

class AssistantMarkdown extends StatelessWidget {
  const AssistantMarkdown({
    super.key,
    required this.data,
    this.isStreaming = false,
  });

  final String data;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final blocks = _parseBlocks(data);
    final widgets = <Widget>[];

    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final isLast = i == blocks.length - 1;
      widgets.add(_buildBlock(context, block, showCursor: isStreaming && isLast));
      if (!isLast) {
        widgets.add(const SizedBox(height: AppSpacing.sm));
      }
    }

    if (widgets.isEmpty && isStreaming) {
      widgets.add(const _StreamingCursor());
    }

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: widgets,
      ),
    );
  }

  Widget _buildBlock(
    BuildContext context,
    _MdBlock block, {
    required bool showCursor,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bodyStyle = theme.textTheme.bodyMedium?.copyWith(height: 1.48);

    switch (block.type) {
      case _MdBlockType.heading:
        final headingStyle = switch (block.level) {
          1 => theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          2 => theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          _ => theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
        };
        return _richText(
          context,
          block.text,
          headingStyle,
          showCursor: showCursor,
        );

      case _MdBlockType.bulletList:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < block.items.length; i++)
              Padding(
                padding: EdgeInsets.only(
                  bottom: i == block.items.length - 1 ? 0 : 4,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7, right: 8, left: 2),
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _richText(
                        context,
                        block.items[i],
                        bodyStyle,
                        showCursor: showCursor && i == block.items.length - 1,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );

      case _MdBlockType.numberedList:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < block.items.length; i++)
              Padding(
                padding: EdgeInsets.only(
                  bottom: i == block.items.length - 1 ? 0 : 4,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(
                        '${i + 1}.',
                        style: bodyStyle?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _richText(
                        context,
                        block.items[i],
                        bodyStyle,
                        showCursor: showCursor && i == block.items.length - 1,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );

      case _MdBlockType.codeBlock:
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF191916) : const Color(0xFFEDEAE2),
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            border: Border.all(
              color: isDark ? const Color(0xFF3E3D37) : AppColors.border,
            ),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              block.text,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                height: 1.45,
              ),
            ),
          ),
        );

      case _MdBlockType.table:
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(
                color: isDark ? const Color(0xFF3E3D37) : AppColors.border,
              ),
              borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            ),
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.symmetric(
                inside: BorderSide(
                  color: isDark ? const Color(0xFF3E3D37) : AppColors.border,
                ),
              ),
              children: [
                for (var r = 0; r < block.rows.length; r++)
                  TableRow(
                    decoration: r == 0
                        ? BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.1),
                          )
                        : null,
                    children: [
                      for (final cell in block.rows[r])
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                            vertical: AppSpacing.xs + 2,
                          ),
                          child: _richText(
                            context,
                            cell,
                            r == 0
                                ? theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  )
                                : theme.textTheme.bodySmall,
                            showCursor: false,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );

      case _MdBlockType.paragraph:
        return _richText(
          context,
          block.text,
          bodyStyle,
          showCursor: showCursor,
        );
    }
  }

  Widget _richText(
    BuildContext context,
    String text,
    TextStyle? baseStyle, {
    required bool showCursor,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final spans = _parseInline(context, text, baseStyle, isDark);
    if (showCursor) {
      spans.add(
        TextSpan(
          text: ' ▍',
          style: baseStyle?.copyWith(color: AppColors.primary),
        ),
      );
    }
    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }

  List<InlineSpan> _parseInline(
    BuildContext context,
    String text,
    TextStyle? baseStyle,
    bool isDark,
  ) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(r'(`[^`]+`|\*\*[^*]+\*\*|\*[^*]+\*)');
    var start = 0;

    for (final match in pattern.allMatches(text)) {
      if (match.start > start) {
        spans.add(TextSpan(text: text.substring(start, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('**') && token.endsWith('**') && token.length > 4) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: baseStyle?.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      } else if (token.startsWith('`') &&
          token.endsWith('`') &&
          token.length > 2) {
        spans.add(
          TextSpan(
            text: ' ${token.substring(1, token.length - 1)} ',
            style: baseStyle?.copyWith(
              fontFamily: 'monospace',
              fontSize: (baseStyle.fontSize ?? 14) - 1,
              backgroundColor: isDark
                  ? const Color(0xFF33322B)
                  : const Color(0xFFEAE5DC),
            ),
          ),
        );
      } else if (token.startsWith('*') &&
          token.endsWith('*') &&
          token.length > 2) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: baseStyle?.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        spans.add(TextSpan(text: token));
      }
      start = match.end;
    }

    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start)));
    }
    return spans;
  }

  List<_MdBlock> _parseBlocks(String input) {
    final lines = input.replaceAll('\r\n', '\n').split('\n');
    final blocks = <_MdBlock>[];
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      if (trimmed.startsWith('```')) {
        final codeLines = <String>[];
        i++;
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          codeLines.add(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        blocks.add(
          _MdBlock(type: _MdBlockType.codeBlock, text: codeLines.join('\n')),
        );
        continue;
      }

      final headingMatch = RegExp(r'^(#{1,3})\s+(.+)$').firstMatch(trimmed);
      if (headingMatch != null) {
        blocks.add(
          _MdBlock(
            type: _MdBlockType.heading,
            level: headingMatch.group(1)!.length,
            text: headingMatch.group(2)!.trim(),
          ),
        );
        i++;
        continue;
      }

      if (_isTableRow(trimmed) &&
          i + 1 < lines.length &&
          _isTableSeparator(lines[i + 1].trim())) {
        final rows = <List<String>>[];
        rows.add(_splitTableRow(trimmed));
        i += 2; // skip header & separator
        while (i < lines.length && _isTableRow(lines[i].trim())) {
          rows.add(_splitTableRow(lines[i].trim()));
          i++;
        }
        final maxCols = rows.fold<int>(
          0,
          (prev, r) => r.length > prev ? r.length : prev,
        );
        final normalized = rows
            .map(
              (r) => [
                ...r,
                for (var c = r.length; c < maxCols; c++) '',
              ],
            )
            .toList();
        blocks.add(_MdBlock(type: _MdBlockType.table, rows: normalized));
        continue;
      }

      if (RegExp(r'^[-*]\s+').hasMatch(trimmed)) {
        final items = <String>[];
        while (i < lines.length &&
            RegExp(r'^[-*]\s+').hasMatch(lines[i].trim())) {
          items.add(lines[i].trim().replaceFirst(RegExp(r'^[-*]\s+'), ''));
          i++;
        }
        blocks.add(_MdBlock(type: _MdBlockType.bulletList, items: items));
        continue;
      }

      if (RegExp(r'^\d+\.\s+').hasMatch(trimmed)) {
        final items = <String>[];
        while (i < lines.length &&
            RegExp(r'^\d+\.\s+').hasMatch(lines[i].trim())) {
          items.add(lines[i].trim().replaceFirst(RegExp(r'^\d+\.\s+'), ''));
          i++;
        }
        blocks.add(_MdBlock(type: _MdBlockType.numberedList, items: items));
        continue;
      }

      final paraLines = <String>[];
      while (i < lines.length) {
        final next = lines[i].trim();
        if (next.isEmpty ||
            next.startsWith('```') ||
            RegExp(r'^(#{1,3})\s+').hasMatch(next) ||
            RegExp(r'^[-*]\s+').hasMatch(next) ||
            RegExp(r'^\d+\.\s+').hasMatch(next)) {
          break;
        }
        if (_isTableRow(next) &&
            i + 1 < lines.length &&
            _isTableSeparator(lines[i + 1].trim())) {
          break;
        }
        paraLines.add(lines[i].trimRight());
        i++;
      }
      blocks.add(
        _MdBlock(type: _MdBlockType.paragraph, text: paraLines.join('\n')),
      );
    }

    return blocks;
  }

  bool _isTableRow(String line) => line.startsWith('|') && line.contains('|');

  bool _isTableSeparator(String line) =>
      RegExp(r'^\|?[\s:\-|]+\|?$').hasMatch(line) && line.contains('-');

  List<String> _splitTableRow(String line) {
    var trimmed = line.trim();
    if (trimmed.startsWith('|')) trimmed = trimmed.substring(1);
    if (trimmed.endsWith('|')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed.split('|').map((c) => c.trim()).toList();
  }
}

class _StreamingCursor extends StatelessWidget {
  const _StreamingCursor();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          'Menyusun analisis...',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: context.appTextSecondary,
          ),
        ),
      ],
    );
  }
}

enum _MdBlockType {
  heading,
  bulletList,
  numberedList,
  codeBlock,
  table,
  paragraph,
}

class _MdBlock {
  const _MdBlock({
    required this.type,
    this.text = '',
    this.level = 1,
    this.items = const [],
    this.rows = const [],
  });

  final _MdBlockType type;
  final String text;
  final int level;
  final List<String> items;
  final List<List<String>> rows;
}
