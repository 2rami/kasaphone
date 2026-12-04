import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// 24 격자, 1.6 선 굵기의 단순한 윤곽 아이콘
class Ico {
  static const phone =
      '<path d="M6.6 3.5h2.6l1.4 4-1.9 1.3a12 12 0 0 0 6.5 6.5l1.3-1.9 4 1.4v2.6a2 2 0 0 1-2.2 2A16.5 16.5 0 0 1 4.6 5.7a2 2 0 0 1 2-2.2z"/>';
  static const message = '<path d="M4 5.5h16v10.5H9l-5 3.5z"/>';
  static const clock = '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>';
  static const send = '<path d="M4.5 12h13M13 6.5 18.5 12 13 17.5"/>';
  static const end = '<path d="M3.5 13.2c5-4.3 12-4.3 17 0l-1.6 2.6-3.6-1.1v-2.3a11 11 0 0 0-6.6 0v2.3l-3.6 1.1z"/>';
  static const refresh = '<path d="M19 12a7 7 0 1 1-2.1-5M19 4.5V7h-2.5"/>';
  static const search = '<circle cx="11" cy="11" r="6"/><path d="m15.5 15.5 4 4"/>';
  static const person = '<circle cx="12" cy="9" r="3.5"/><path d="M5.5 19.5a6.5 6.5 0 0 1 13 0"/>';
  static const compose = '<path d="M5 19h4L19 9l-4-4L5 15z"/><path d="m13.5 6.5 4 4"/>';
  static const back = '<path d="M14.5 6 8.5 12l6 6"/>';
  static const del = '<path d="M9 6.5h10.5v11H9L3.5 12z"/><path d="m12 9.5 5 5m0-5-5 5"/>';
  static const spark = '<path d="M12 3.5 13.8 10 20.5 12l-6.7 2L12 20.5 10.2 14 3.5 12l6.7-2z"/>';
  static const inArrow = '<path d="M17 7 7 17M7 9.5V17h7.5"/>';
  static const outArrow = '<path d="M7 17 17 7M9.5 7H17v7.5"/>';
  static const bluetooth = '<path d="m7 7.5 10 9-5 4.5v-18l5 4.5-10 9"/>';
  static const headphones =
      '<path d="M4.5 15.5V12a7.5 7.5 0 0 1 15 0v3.5"/><rect x="3.5" y="14" width="4" height="6" rx="1.5"/><rect x="16.5" y="14" width="4" height="6" rx="1.5"/>';
  static const mic = '<rect x="9" y="3.5" width="6" height="11" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v2.5"/>';

  static Widget of(String body, Color color, {double size = 20, double stroke = 1.6, bool fill = false}) {
    final hex = '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    final paint = fill ? 'fill="$hex" stroke="none"' : 'fill="none" stroke="$hex" stroke-width="$stroke" stroke-linecap="round" stroke-linejoin="round"';
    return SvgPicture.string('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" $paint>$body</svg>', width: size, height: size);
  }
}
