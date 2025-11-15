import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:device_apps/device_apps.dart';
import '../theme.dart';

class AppIcon extends StatefulWidget {
  final String package;
  final String fallbackLetter;

  const AppIcon({
    super.key,
    required this.package,
    required this.fallbackLetter,
  });

  @override
  State<AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<AppIcon> {
  Uint8List? bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final app = await DeviceApps.getApp(widget.package, true);
      if (!mounted || app == null) return;
      if (app is ApplicationWithIcon && app.icon != null) {
        setState(() => bytes = app.icon);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (bytes != null && bytes!.isNotEmpty) {
      return CircleAvatar(
        radius: 22,
        backgroundImage: MemoryImage(bytes!),
      );
    }
    return CircleAvatar(
      radius: 22,
      backgroundColor: AppColors.mint.withValues(alpha: 64),
      child: Text(
        widget.fallbackLetter,
        style: const TextStyle(
          color: AppColors.ink,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}