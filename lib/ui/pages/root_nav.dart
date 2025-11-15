import 'package:flutter/material.dart';
import 'home_page.dart';

class RootNav extends StatefulWidget {
  const RootNav({super.key});
  
  @override
  State<RootNav> createState() => _RootNavState();
}

class _RootNavState extends State<RootNav> {
  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: HomePage(),
    );
  }
}