import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:device_apps/device_apps.dart';
import '../theme.dart';
import '../../utils/app_name_formatter.dart';

class AppPickerPage extends StatefulWidget {
  const AppPickerPage({super.key});

  @override
  State<AppPickerPage> createState() => _AppPickerPageState();
}

class _AppPickerPageState extends State<AppPickerPage> {
  List<Application> _apps = [], _filtered = [];
  final _searchCtl = TextEditingController();
  bool _loading = true;
  static const MethodChannel _channel = MethodChannel('zensta/permissions');
  Set<String> _userInstalledPackages = {};

  @override
  void initState() {
    super.initState();
    _load();
    _searchCtl.addListener(() {
      final q = _searchCtl.text.toLowerCase();
      setState(() {
        _filtered = _apps
            .where((a) {
              final cleanName = AppNameFormatter.getCleanName(a).toLowerCase();
              return cleanName.contains(q) ||
                  a.appName.toLowerCase().contains(q);
            })
            .toList();
      });
    });
  }

  Future<void> _load() async {
    // Directly get all user-installed, launchable apps with icons
    final installedApps = await DeviceApps.getInstalledApplications(
      includeSystemApps: false,        // only apps you installed (Instagram, WhatsApp, games, etc.)
      includeAppIcons: true,           // we need icons
      onlyAppsWithLaunchIntent: true,  // only apps that can be opened
    );

    // Optional: don’t show your own app in the list
    installedApps.removeWhere(
      (app) => app.packageName == 'com.example.zensta',
    );

    // Sort A → Z by app name
    installedApps.sort(
      (a, b) => a.appName.toLowerCase().compareTo(b.appName.toLowerCase()),
    );

    setState(() {
      _apps = installedApps;
      _filtered = installedApps;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Select app")),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: TextField(
                    controller: _searchCtl,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: "Search apps",
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.builder(
                    itemCount: _filtered.length,
                    itemBuilder: (_, i) {
                      final app = _filtered[i];
                      final iconBytes =
                          (app is ApplicationWithIcon) ? app.icon : null;
                      final ImageProvider<Object>? iconProvider =
                          (iconBytes != null && iconBytes.isNotEmpty)
                              ? MemoryImage(iconBytes)
                              : null;

                      final cleanName = AppNameFormatter.getCleanName(app);

                      return Container(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black12,
                              blurRadius: 8,
                              offset: Offset(0, 4),
                            )
                          ],
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            color: AppColors.card,
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor:
                                    AppColors.mint.withValues(alpha: 51),
                                backgroundImage: iconProvider,
                                child: iconProvider == null
                                    ? Text(
                                        cleanName.isNotEmpty
                                            ? cleanName[0].toUpperCase()
                                            : "?",
                                        style: const TextStyle(
                                          color: AppColors.ink,
                                        ),
                                      )
                                    : null,
                              ),
                              title: Text(
                                cleanName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => Navigator.pop(context, app),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
