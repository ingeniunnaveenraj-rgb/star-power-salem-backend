import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';

const navy = Color(0xFF111E36);
const navySoft = Color(0xFF243758);
const gold = Color(0xFFE7C991);
const paper = Color(0xFFF3F5F9);
const line = Color(0xFFE0E6EF);
const muted = Color(0xFF53647D);

ThemeData brandTheme() => ThemeData(
  useMaterial3: true,
  scaffoldBackgroundColor: paper,
  colorScheme: ColorScheme.fromSeed(seedColor: navySoft, primary: navy, surface: Colors.white),
  textTheme: const TextTheme(
    displaySmall: TextStyle(fontFamily: 'serif', color: navy, fontWeight: FontWeight.w500, height: 1.14),
    headlineSmall: TextStyle(color: navy, fontWeight: FontWeight.w700, letterSpacing: -.6),
    titleMedium: TextStyle(color: navy, fontWeight: FontWeight.w700),
    bodyMedium: TextStyle(color: muted, height: 1.45),
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true, fillColor: Colors.white,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: line)),
    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: line)),
    contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 15),
  ),
  navigationBarTheme: const NavigationBarThemeData(backgroundColor: Colors.white, indicatorColor: Color(0xFFE6EDF9)),
  filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
    minimumSize: const Size(0, 46), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
  )),
);

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 43});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size,
    decoration: BoxDecoration(color: navySoft, borderRadius: BorderRadius.circular(13), border: Border.all(color: Colors.white24)),
    child: Icon(Icons.auto_awesome_rounded, color: gold, size: size * .57),
  );
}

class ProductBar extends StatelessWidget implements PreferredSizeWidget {
  const ProductBar({super.key, required this.role, required this.onSignOut});
  final String role;
  final VoidCallback onSignOut;

  @override
  Size get preferredSize => const Size.fromHeight(75);

  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: 75, backgroundColor: navy, foregroundColor: Colors.white, titleSpacing: 20,
    title: Row(children: [
      const BrandMark(), const SizedBox(width: 11),
      Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(role.toUpperCase(), style: const TextStyle(color: gold, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.9)),
        const SizedBox(height: 2),
        const Text('Star Power Salem', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
      ])),
    ]),
    actions: [IconButton(onPressed: onSignOut, icon: const Icon(Icons.logout_rounded), tooltip: 'Sign out'), const SizedBox(width: 10)],
  );
}

class BannerPanel extends StatelessWidget {
  const BannerPanel({super.key, required this.eyebrow, required this.title, required this.detail, this.icon = Icons.auto_awesome});
  final String eyebrow;
  final String title;
  final String detail;
  final IconData icon;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(22),
    child: Stack(children: [
      Positioned.fill(child: CustomPaint(painter: _SignalPattern())),
      Positioned(right: 18, top: 20, child: Icon(icon, color: gold.withValues(alpha: .8), size: 24)),
      Padding(padding: const EdgeInsets.fromLTRB(21, 21, 34, 22), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(eyebrow.toUpperCase(), style: const TextStyle(color: gold, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.85)),
          const SizedBox(height: 8),
          Text(title, style: const TextStyle(color: Colors.white, fontFamily: 'serif', fontSize: 31, height: 1.09)),
          const SizedBox(height: 10),
          Text(detail, style: const TextStyle(color: Color(0xFFD0D7E6), fontSize: 13, height: 1.4)),
        ],
      )),
    ]),
  );
}

class _SignalPattern extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..shader = const LinearGradient(colors: [navy, navySoft]).createShader(rect));
    final stroke = Paint()..color = gold.withValues(alpha: .13)..style = PaintingStyle.stroke..strokeWidth = 1;
    final center = Offset(size.width + 20, size.height + 30);
    for (final radius in [60.0, 92.0, 124.0, 156.0, 188.0]) { canvas.drawCircle(center, radius, stroke); }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(color: Colors.white, border: Border.all(color: line), borderRadius: BorderRadius.circular(16)),
    child: child,
  );
}

class EmptyPanel extends StatelessWidget {
  const EmptyPanel({super.key, required this.icon, required this.title, required this.detail});
  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Panel(child: Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Column(children: [
      Icon(icon, size: 28, color: navySoft), const SizedBox(height: 10),
      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4), Text(detail, textAlign: TextAlign.center),
    ]),
  ));
}

class InlineNotice extends StatelessWidget {
  const InlineNotice(this.message, {super.key, this.error = false});
  final String message;
  final bool error;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(color: error ? const Color(0xFFFBEDEB) : const Color(0xFFE9EFF9), borderRadius: BorderRadius.circular(12)),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(error ? Icons.error_outline : Icons.info_outline, size: 18, color: error ? const Color(0xFF933D35) : navySoft),
      const SizedBox(width: 9), Expanded(child: Text(message, style: TextStyle(color: error ? const Color(0xFF78332D) : navy))),
    ]),
  );
}

class CopyrightLink extends StatelessWidget {
  const CopyrightLink({super.key});

  @override
  Widget build(BuildContext context) => Center(child: TextButton(
    onPressed: () async {
      try { await device.invokeMethod('site'); }
      on PlatformException { if (context.mounted) toast(context, 'Could not open the website.'); }
    },
    child: const Text('Copyright © NDS Tech Solution', style: TextStyle(fontSize: 12, color: muted, decoration: TextDecoration.underline)),
  ));
}

void toast(BuildContext context, String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

ListView panelList(List<Widget> children, {Key? key}) => ListView(
  key: key, physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
  children: [for (final child in children) Padding(padding: const EdgeInsets.only(bottom: 12), child: child), const CopyrightLink()],
);
