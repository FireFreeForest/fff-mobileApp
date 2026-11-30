import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class AppShell extends StatelessWidget {
  const AppShell({
    super.key,
    this.navigationShell,
    this.location,
    this.child,
  }) : assert(
         navigationShell != null || (location != null && child != null),
         'Either navigationShell or both location and child must be provided.',
       );

  final StatefulNavigationShell? navigationShell;
  final String? location;
  final Widget? child;

  int get _selectedIndex {
    if (navigationShell != null) {
      return navigationShell!.currentIndex;
    }
    final path = location ?? '';
    if (path.startsWith('/nodes')) return 1;
    if (path.startsWith('/assistant')) return 2;
    if (path.startsWith('/analytics')) return 3;
    if (path.startsWith('/history')) return 4;
    return 0;
  }

  void _onDestinationSelected(BuildContext context, int index) {
    if (navigationShell != null) {
      navigationShell!.goBranch(
        index,
        initialLocation: index == navigationShell!.currentIndex,
      );
      return;
    }
    switch (index) {
      case 0:
        context.go('/status');
        break;
      case 1:
        context.go('/nodes');
        break;
      case 2:
        context.go('/assistant');
        break;
      case 3:
        context.go('/analytics');
        break;
      case 4:
        context.go('/history');
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: navigationShell ?? child!,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          _onDestinationSelected(context, index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map_rounded),
            label: 'Status',
          ),
          NavigationDestination(
            icon: Icon(Icons.sensors_outlined),
            selectedIcon: Icon(Icons.sensors_rounded),
            label: 'Node',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome_rounded),
            label: 'Asisten',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics_rounded),
            label: 'Analitik',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history_rounded),
            label: 'Riwayat',
          ),
        ],
      ),
    );
  }
}
