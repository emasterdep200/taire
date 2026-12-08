import 'package:flutter/foundation.dart';

/// Monospaced font for terminals and code. "monospace" is a fontconfig alias
/// that only exists on Linux: on macOS/Windows it falls back to a proportional
/// font, which the terminal then stretches into its cells.
final String monoFont = switch (defaultTargetPlatform) {
  TargetPlatform.macOS || TargetPlatform.iOS => 'Menlo',
  TargetPlatform.windows => 'Consolas',
  _ => 'monospace',
};

/// Fallbacks for glyphs missing in [monoFont] (box drawing, emoji, CJK…).
const monoFontFallback = [
  'JetBrains Mono', 'SF Mono', 'Menlo', 'Monaco', 'DejaVu Sans Mono', 'Noto Sans Mono',
  'Cascadia Mono', 'Consolas', 'Liberation Mono',
  'Apple Color Emoji', 'Noto Color Emoji', 'Segoe UI Emoji',
];
