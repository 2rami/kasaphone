import 'package:flutter/material.dart';

/// ATOM Matrix 앞면의 5x5 불빛을 닮은 상태 표시. 키트 LED 와 같은 무늬를 쓴다.
class MatrixGlyph extends StatelessWidget {
  final List<String> rows; // 「#」 켜짐, 「.」 꺼짐
  final Color on, off;
  final double size;
  const MatrixGlyph(this.rows, {super.key, required this.on, required this.off, this.size = 22});

  static const none = ['.....', '.....', '.....', '.....', '.....'];
  static const waiting = ['.....', '.....', '..#..', '.....', '.....'];
  static const linked = ['.....', '.###.', '.#.#.', '.###.', '.....'];
  static const talking = ['..#..', '.###.', '#####', '.###.', '..#..'];

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _P(rows, on, off));
}

class _P extends CustomPainter {
  final List<String> rows;
  final Color on, off;
  _P(this.rows, this.on, this.off);

  @override
  void paint(Canvas c, Size s) {
    final cell = s.width / 5;
    final r = cell * 0.34;
    for (var y = 0; y < 5; y++) {
      for (var x = 0; x < 5; x++) {
        final lit = rows[y][x] == '#';
        c.drawCircle(Offset(cell * (x + 0.5), cell * (y + 0.5)), r, Paint()..color = lit ? on : off);
      }
    }
  }

  @override
  bool shouldRepaint(_P o) => o.rows != rows || o.on != on || o.off != off;
}
