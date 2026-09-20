import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import '../../domain/rule/inline_parser.dart';

/// Resolves an `assets/<assetId>` reference to a local file path, if installed.
typedef AssetPathResolver = String? Function(String assetId);

/// Source quotes attached to the current section.
class ReaderHighlights extends InheritedWidget {
  const ReaderHighlights({
    super.key,
    required this.quotes,
    required super.child,
    this.background,
  });

  final List<String> quotes;
  final Color? background;

  @override
  bool updateShouldNotify(ReaderHighlights oldWidget) =>
      background != oldWidget.background || !listEquals(quotes, oldWidget.quotes);
}

/// Renders inline text using the token stream from the inline parser.
class InlineText extends StatefulWidget {
  const InlineText({
    super.key,
    required this.text,
    required this.style,
    this.onLinkTap,
    this.assetPathResolver,
    this.maxImageHeight = 320,
  });

  final String text;
  final TextStyle style;
  final void Function(String href)? onLinkTap;
  final AssetPathResolver? assetPathResolver;
  final double maxImageHeight;

  @override
  State<InlineText> createState() => _InlineTextState();
}

class _InlineTextState extends State<InlineText> {
  final List<TapGestureRecognizer> _recognizers = [];
  List<InlineToken> _tokens = const [];

  @override
  void initState() {
    super.initState();
    _tokens = parseInlineText(widget.text);
  }

  @override
  void didUpdateWidget(covariant InlineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _tokens = parseInlineText(widget.text);
      _disposeRecognizers();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final blocks = <Widget>[];
    final inlineTokens = <InlineToken>[];

    void flushInlineTokens() {
      if (inlineTokens.isEmpty) return;
      final span = TextSpan(
        style: widget.style,
        children: inlineTokens.expand((token) => _spanFor(token, widget.style)).toList(growable: false),
      );
      final highlights =
          context.dependOnInheritedWidgetOfExactType<ReaderHighlights>();
      blocks.add(Text.rich(_highlight(span, highlights)));
      inlineTokens.clear();
    }

    for (final token in _tokens) {
      if (token case DisplayMathToken(:final value)) {
        flushInlineTokens();
        blocks.add(_displayMath(value));
      } else {
        inlineTokens.add(token);
      }
    }
    flushInlineTokens();

    if (blocks.isEmpty) return const SizedBox.shrink();
    if (blocks.length == 1) return blocks.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: blocks,
    );
  }

  TextSpan _highlight(TextSpan span, ReaderHighlights? highlights) {
    final quotes = highlights?.quotes ?? const <String>[];
    if (quotes.isEmpty) return span;
    final text = span.toPlainText(includeSemanticsLabels: false);
    final ranges = <TextRange>[];
    for (final quote in quotes.where((quote) => quote.isNotEmpty)) {
      final start = text.indexOf(quote);
      if (start >= 0) ranges.add(TextRange(start: start, end: start + quote.length));
    }
    if (ranges.isEmpty) return span;

    final darkText = widget.style.color == null || widget.style.color!.computeLuminance() < 0.5;
    final background = highlights?.background ??
        (darkText ? const Color(0xFFFFE49A) : const Color(0xFF66501E));
    var offset = 0;

    InlineSpan mark(InlineSpan node) {
      if (node is! TextSpan) {
        offset += node.toPlainText(includeSemanticsLabels: false).length;
        return node;
      }
      final value = node.text ?? '';
      final start = offset;
      offset += value.length;
      final bounds = <int>{start, offset};
      for (final range in ranges) {
        if (range.start < offset && range.end > start) {
          bounds.add(range.start.clamp(start, offset));
          bounds.add(range.end.clamp(start, offset));
        }
      }
      final cuts = bounds.toList()..sort();
      final children = <InlineSpan>[
        for (var i = 0; i + 1 < cuts.length; i++)
          TextSpan(
            text: value.substring(cuts[i] - start, cuts[i + 1] - start),
            recognizer: node.recognizer,
            style: ranges.any((range) => range.start <= cuts[i] && cuts[i] < range.end)
                ? TextStyle(backgroundColor: background)
                : null,
          ),
        ...?node.children?.map(mark),
      ];
      return TextSpan(style: node.style, recognizer: node.recognizer, children: children);
    }

    return mark(span) as TextSpan;
  }

  Widget _displayMath(String expression) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: constraints.hasBoundedWidth ? constraints.maxWidth : 0,
              ),
              child: Center(child: _math(expression, display: true, style: widget.style)),
            ),
          ),
        ),
      );

  Widget _math(String expression, {required bool display, required TextStyle style}) => Math.tex(
        expression,
        mathStyle: display ? MathStyle.display : MathStyle.text,
        textStyle: style,
        onErrorFallback: (_) => Text(expression, style: style),
      );

  Iterable<InlineSpan> _spanFor(InlineToken token, TextStyle style) {
    switch (token) {
      case TextToken(:final value):
        return [TextSpan(text: value)];
      case SoftBreakToken():
        return const [TextSpan(text: '\n')];
      case CodeToken(:final value):
        return [
          TextSpan(
            text: value,
            style: style.copyWith(
              fontFamily: 'monospace',
              backgroundColor: style.color?.withValues(alpha: 0.08),
            ),
          ),
        ];
      case MathToken(:final value):
        return [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _math(value, display: false, style: style),
          ),
        ];
      case DisplayMathToken(:final value):
        return [TextSpan(text: value)];
      case StrongToken(:final children):
        return children.expand((child) => _spanFor(child, style.copyWith(fontWeight: FontWeight.w700)));
      case EmphasisToken(:final children):
        return children.expand((child) => _spanFor(child, style.copyWith(fontStyle: FontStyle.italic)));
      case StrikethroughToken(:final children):
        return children.expand((child) => _spanFor(child, style.copyWith(decoration: TextDecoration.lineThrough)));
      case LinkToken(:final href, :final children):
        final recognizer = TapGestureRecognizer()
          ..onTap = () => widget.onLinkTap?.call(href);
        _recognizers.add(recognizer);
        return [
          TextSpan(
            children: children.expand((child) => _spanFor(child, linkStyle(style))).toList(growable: false),
            recognizer: recognizer,
          ),
        ];
      case InlineImageToken(:final src, :final alt):
        return [_inlineImage(src, alt)];
    }
  }

  InlineSpan _inlineImage(String src, String alt) {
    final assetId = RegExp(r'(?:^|/)assets/([^/]+)$').firstMatch(src)?.group(1);
    final localPath = assetId == null ? null : widget.assetPathResolver?.call(assetId);
    final image = localPath != null
        ? Image.file(
            File(localPath),
            height: widget.maxImageHeight,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => _imagePlaceholder(alt),
          )
        : _imagePlaceholder(alt);
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: image,
      ),
    );
  }

  Widget _imagePlaceholder(String alt) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Icon(Icons.image_outlined, size: 18, semanticLabel: alt.isEmpty ? '图片' : alt),
      );
}

TextStyle linkStyle(TextStyle style) => style.copyWith(
      color: style.color,
      decoration: TextDecoration.underline,
      decorationColor: style.color?.withValues(alpha: 0.5),
    );
