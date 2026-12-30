import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import 'compact_pagination.dart';

/// A bounded desktop table. Pass all filtered items, and change the key when
/// switching filters to reset navigation without resetting on live updates.
class AdaptiveTable<T> extends StatelessWidget {
  const AdaptiveTable({
    super.key,
    required this.header,
    required this.items,
    required this.rowHeight,
    required this.rowBuilder,
    this.emptyState,
    this.isLoading = false,
  }) : assert(rowHeight > 0);

  final Widget header;
  final List<T> items;
  final double rowHeight;
  final Widget Function(T item, bool isLastOnPage) rowBuilder;
  final Widget? emptyState;

  /// Hide stale rows during a refresh, preserving the page until results arrive.
  final bool isLoading;

  static const _edge = BorderSide(color: AppColors.border);
  static const _radius = Radius.circular(8);
  static const _footerHeight = 28.0;
  static const _gap = 16.0;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: const BoxDecoration(
            border: Border(top: _edge, left: _edge, right: _edge),
            borderRadius: BorderRadius.vertical(top: _radius),
          ),
          child: header,
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The header can wrap. Measure below it, trying the full body
              // first so the footer never creates an unnecessary extra page.
              final height = constraints.maxHeight - _edge.width;
              final fits = items.length * rowHeight <= height;
              final gap = (height - _footerHeight - rowHeight).clamp(0.0, _gap);
              final available = fits ? height : height - _footerHeight - gap;
              return _TableBody<T>(
                table: this,
                capacity: math.max(1, available ~/ rowHeight),
                gap: gap,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TableBody<T> extends StatefulWidget {
  const _TableBody({
    required this.table,
    required this.capacity,
    required this.gap,
  });

  final AdaptiveTable<T> table;
  final int capacity;
  final double gap;

  int get pageCount => (table.items.length / capacity).ceil();

  @override
  State<_TableBody<T>> createState() => _TableBodyState<T>();
}

class _TableBodyState<T> extends State<_TableBody<T>> {
  int _page = 1;

  @override
  void didUpdateWidget(_TableBody<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.table.isLoading) return;
    // Persist the clamp so an old page cannot reappear after regrowth.
    _page = _page.clamp(1, math.max(1, widget.pageCount));
  }

  @override
  Widget build(BuildContext context) {
    final table = widget.table;
    if (table.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    final count = table.items.length;
    final start = (_page - 1) * widget.capacity;
    final end = (start + widget.capacity).clamp(0, count);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Container(
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(
                bottom: AdaptiveTable._edge,
                left: AdaptiveTable._edge,
                right: AdaptiveTable._edge,
              ),
              borderRadius: BorderRadius.vertical(
                bottom: AdaptiveTable._radius,
              ),
            ),
            child: count == 0
                ? Center(child: table.emptyState)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = start; i < end; i++)
                        SizedBox(
                          key: ValueKey(i),
                          height: table.rowHeight,
                          child: table.rowBuilder(table.items[i], i == end - 1),
                        ),
                    ],
                  ),
          ),
        ),
        if (widget.pageCount > 1) ...[
          SizedBox(height: widget.gap),
          SizedBox(
            height: AdaptiveTable._footerHeight,
            child: CompactPagination(
              currentPage: _page,
              totalPages: widget.pageCount,
              startItem: start + 1,
              endItem: end,
              totalItems: count,
              onPageChanged: (page) => setState(() => _page = page),
            ),
          ),
        ],
      ],
    );
  }
}
