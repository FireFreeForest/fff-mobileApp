import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../core/config/app_config.dart';
import '../../core/network/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/risk_style.dart';
import '../../core/utils/date_format_utils.dart';
import '../../data/command_repository.dart';
import '../../data/device_repository.dart';
import '../../models/command.dart';
import '../../models/device.dart';
import '../../models/device_status.dart';
import '../../models/realtime_event.dart';
import '../../services/realtime_service.dart';
import '../../services/realtime_updater.dart';
import '../../shared/widgets/app_logo.dart';
import '../../state/auth_controller.dart';

const _defaultCenter = LatLng(-2.5, 118.0);
const _defaultZoom = 4.5;
const _sheetCollapsed = 0.28;

// Subtle dark-mode inversion matrix for OpenStreetMap tiles so night/dark theme
// viewing stays high-contrast without introducing unreliable third-party tiles.
const List<double> _darkTileMatrix = <double>[
  -0.88, 0, 0, 0, 238,
  0, -0.88, 0, 0, 234,
  0, 0, -0.88, 0, 224,
  0, 0, 0, 1, 0,
];

enum _StatusFilter { all, danger, warning, offline }

extension on _StatusFilter {
  String get label {
    return switch (this) {
      _StatusFilter.all => 'Semua',
      _StatusFilter.danger => 'Bahaya',
      _StatusFilter.warning => 'Waspada',
      _StatusFilter.offline => 'Offline',
    };
  }

  Color color(BuildContext context) {
    return switch (this) {
      _StatusFilter.all => context.appTextPrimary,
      _StatusFilter.danger => AppColors.danger,
      _StatusFilter.warning => AppColors.warning,
      _StatusFilter.offline => context.appTextMuted,
    };
  }

  bool matches(DeviceStatus status) {
    return switch (this) {
      _StatusFilter.all => true,
      _StatusFilter.danger =>
        status.riskLevel == RiskLevel.bahaya ||
            status.riskLevel == RiskLevel.darurat,
      _StatusFilter.warning => status.riskLevel == RiskLevel.waspada,
      _StatusFilter.offline => status.connection == DeviceConnection.offline,
    };
  }
}

class StatusScreen extends StatefulWidget {
  const StatusScreen({super.key});

  @override
  State<StatusScreen> createState() => _StatusScreenState();
}

class _StatusScreenState extends State<StatusScreen>
    with SingleTickerProviderStateMixin {
  final MapController _mapController = MapController();
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();
  final TextEditingController _searchController = TextEditingController();
  late final AnimationController _cameraAnimController;

  List<DeviceStatus> _statuses = const [];
  DeviceStatus? _selected;
  _StatusFilter _filter = _StatusFilter.all;
  String _searchQuery = '';
  bool _showSearch = false;
  bool _loading = true;
  bool _mapReady = false;
  bool _hasFitted = false;
  bool _zoomAutoLabels = false;
  bool? _labelOverride;
  bool? _darkMapOverride;
  bool _legendExpanded = false;
  bool _requestingTelemetry = false;
  String? _error;
  int _loadGeneration = 0;
  int _selectionSeq = 0;
  StreamSubscription<RealtimeEvent>? _realtimeSubscription;

  @override
  void initState() {
    super.initState();
    _cameraAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _realtimeSubscription = context.read<RealtimeService>().events.listen(
      _onRealtimeEvent,
    );
    _load();
  }

  @override
  void dispose() {
    _realtimeSubscription?.cancel();
    _cameraAnimController.dispose();
    _searchController.dispose();
    _sheetController.dispose();
    _mapController.dispose();
    super.dispose();
  }

  T? _maybeRead<T>() {
    try {
      return context.read<T>();
    } catch (_) {
      return null;
    }
  }

  int _compareStatuses(DeviceStatus a, DeviceStatus b) {
    final urgency = b.riskLevel.urgency.compareTo(a.riskLevel.urgency);
    if (urgency != 0) return urgency;
    return a.device.deviceId.compareTo(b.device.deviceId);
  }

  void _onRealtimeEvent(RealtimeEvent event) {
    if (!mounted) return;

    if (event.type == RealtimeTypes.reconnected) {
      unawaited(_load(showSpinner: false));
      return;
    }

    final deviceId = event.deviceId;
    if (deviceId == null || deviceId.isEmpty) return;

    final index = _statuses.indexWhere(
      (status) =>
          status.device.deviceId == deviceId || status.device.id == deviceId,
    );
    if (index < 0) {
      if (event.isTelemetry || event.type == RealtimeTypes.deviceStatus) {
        unawaited(_load(showSpinner: false));
      }
      return;
    }

    final updated = applyRealtimeToStatus(_statuses[index], event);
    if (identical(updated, _statuses[index])) return;

    setState(() {
      final statuses = [..._statuses];
      statuses[index] = updated;
      statuses.sort(_compareStatuses);
      _statuses = statuses;

      if (_selected?.device.deviceId == deviceId ||
          _selected?.device.id == deviceId) {
        _selected = updated;
      }
    });
    _tryInitialAutoFit();
  }

  List<DeviceStatus> get _visibleStatuses {
    final q = _searchQuery.trim().toLowerCase();
    return _statuses.where((status) {
      if (!_filter.matches(status)) return false;
      if (q.isEmpty) return true;
      return status.device.deviceId.toLowerCase().contains(q) ||
          status.device.displayName.toLowerCase().contains(q) ||
          status.device.locationLabel.toLowerCase().contains(q);
    }).toList();
  }

  List<DeviceStatus> get _locatedStatuses {
    return _visibleStatuses
        .where((status) => status.device.hasLocation)
        .toList();
  }

  int _countFor(_StatusFilter filter) {
    return _statuses.where(filter.matches).length;
  }

  Future<void> _load({bool showSpinner = true}) async {
    final generation = ++_loadGeneration;
    if (showSpinner && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final statuses = await context.read<DeviceRepository>().listStatuses();
      statuses.sort(_compareStatuses);

      if (!mounted || generation != _loadGeneration) return;
      var selectionLost = false;
      setState(() {
        _statuses = statuses;
        _loading = false;
        _error = null;

        final selectedCode = _selected?.device.deviceId;
        final selectedUuid = _selected?.device.id;
        if (selectedCode == null && selectedUuid == null) {
          _selected = null;
        } else {
          final matches = _visibleStatuses
              .where(
                (status) =>
                    (selectedCode != null &&
                        status.device.deviceId == selectedCode) ||
                    (selectedUuid != null && status.device.id == selectedUuid),
              )
              .toList();
          _selected = matches.isEmpty ? null : matches.first;
        }

        selectionLost =
            (selectedCode != null || selectedUuid != null) && _selected == null;
      });

      if (selectionLost) {
        _animateSheet(_sheetCollapsed);
      }
      _tryInitialAutoFit();
    } on ApiException catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _error = 'Status wilayah belum dapat dimuat.';
      });
    }
  }

  void _setFilter(_StatusFilter filter) {
    if (_filter == filter) return;

    setState(() {
      _filter = filter;
      _selected = null;
    });
    _animateSheet(_sheetCollapsed);

    final located = _locatedStatuses;
    if (located.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fitNodes());
    }
  }

  void _toggleSearch() {
    setState(() {
      _showSearch = !_showSearch;
      if (!_showSearch && _searchQuery.isNotEmpty) {
        _searchController.clear();
        _searchQuery = '';
      }
    });
  }

  void _updateSearch(String value) {
    setState(() {
      _searchQuery = value;
      if (_selected != null &&
          !_visibleStatuses.any(
            (s) => s.device.deviceId == _selected!.device.deviceId,
          )) {
        _selected = null;
      }
    });
  }

  void _handleMapReady() {
    _mapReady = true;
    _tryInitialAutoFit();
  }

  void _tryInitialAutoFit() {
    if (!mounted || _hasFitted || !_mapReady) return;
    if (_locatedStatuses.isEmpty) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _hasFitted || !_mapReady) return;
      if (_locatedStatuses.isEmpty) return;
      if (_fitNodes()) {
        _hasFitted = true;
      }
    });
  }

  EdgeInsets _fitBoundsPadding(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final topBarEstimate = mediaPadding.top + (_showSearch ? 172.0 : 124.0);
    final bottomSheetEstimate = size.height * _sheetCollapsed + 24.0;
    final maxVerticalTotal = size.height * 0.62;
    var top = topBarEstimate.clamp(64.0, size.height * 0.32);
    var bottom = bottomSheetEstimate.clamp(72.0, size.height * 0.34);
    if (top + bottom > maxVerticalTotal) {
      final scale = maxVerticalTotal / (top + bottom);
      top *= scale;
      bottom *= scale;
    }
    final left = (size.width * 0.11).clamp(24.0, 56.0);
    final right = (size.width * 0.15).clamp(28.0, 68.0);
    return EdgeInsets.fromLTRB(left, top, right, bottom);
  }

  bool _animateCameraTo(LatLng target, double targetZoom) {
    try {
      final camera = _mapController.camera;
      final startLat = camera.center.latitude;
      final startLng = camera.center.longitude;
      final startZoom = camera.zoom;

      _cameraAnimController.stop();
      _cameraAnimController.reset();

      late VoidCallback listener;
      final animation = CurvedAnimation(
        parent: _cameraAnimController,
        curve: Curves.easeOutCubic,
      );

      listener = () {
        final t = animation.value;
        final lat = startLat + (target.latitude - startLat) * t;
        final lng = startLng + (target.longitude - startLng) * t;
        final zoom = startZoom + (targetZoom - startZoom) * t;
        try {
          _mapController.move(LatLng(lat, lng), zoom);
        } catch (_) {}
      };

      _cameraAnimController.addListener(listener);
      _cameraAnimController.forward().whenCompleteOrCancel(() {
        _cameraAnimController.removeListener(listener);
      });
      return true;
    } catch (_) {
      try {
        _mapController.move(target, targetZoom);
        return true;
      } catch (_) {
        return false;
      }
    }
  }

  bool _fitNodes() {
    final located = _locatedStatuses;
    if (located.isEmpty) {
      _animateCameraTo(_defaultCenter, _defaultZoom);
      return false;
    }

    final points = located
        .map(
          (status) => LatLng(status.device.latitude!, status.device.longitude!),
        )
        .toList();

    if (points.length == 1) {
      return _animateCameraTo(points.first, 12.0);
    }

    final bounds = LatLngBounds.fromPoints(points);
    if ((bounds.north - bounds.south).abs() < 1e-6 &&
        (bounds.east - bounds.west).abs() < 1e-6) {
      return _animateCameraTo(points.first, 12.0);
    }

    try {
      _cameraAnimController.stop();
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: _fitBoundsPadding(context),
          maxZoom: 12.0,
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void _zoomBy(double delta) {
    try {
      final camera = _mapController.camera;
      final nextZoom = (camera.zoom + delta).clamp(4.0, 18.0);
      _animateCameraTo(camera.center, nextZoom);
    } catch (_) {}
  }

  void _focusNode(DeviceStatus status) {
    setState(() {
      if (_selected?.device.deviceId != status.device.deviceId) {
        _selectionSeq++;
      }
      _selected = status;
    });

    if (status.device.hasLocation) {
      final point = LatLng(status.device.latitude!, status.device.longitude!);
      try {
        final currentZoom = _mapController.camera.zoom;
        _animateCameraTo(point, currentZoom < 11.5 ? 11.5 : currentZoom);
      } catch (_) {
        _animateCameraTo(point, 11.5);
      }
    }
  }

  void _selectRelative(int offset) {
    final visible = _visibleStatuses;
    if (visible.isEmpty) return;
    final currentIdx = _selected == null
        ? -1
        : visible.indexWhere(
            (s) => s.device.deviceId == _selected!.device.deviceId,
          );
    final nextIdx = currentIdx < 0
        ? 0
        : (currentIdx + offset + visible.length) % visible.length;
    _focusNode(visible[nextIdx]);
  }

  void _clearSelection() {
    setState(() => _selected = null);
  }

  void _animateSheet(double size) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_sheetController.isAttached) return;
      _sheetController.animateTo(
        size,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _handlePositionChanged(MapCamera camera, bool hasGesture) {
    if (hasGesture && _cameraAnimController.isAnimating) {
      _cameraAnimController.stop();
    }
    final showLabels = camera.zoom >= 10;
    if (showLabels == _zoomAutoLabels) return;
    setState(() => _zoomAutoLabels = showLabels);
  }

  Future<void> _requestTelemetryRefresh(DeviceStatus status) async {
    final commandRepo = _maybeRead<CommandRepository>();
    if (commandRepo == null || _requestingTelemetry) return;

    setState(() => _requestingTelemetry = true);
    try {
      final command = await commandRepo.requestTelemetryRefresh(
        deviceId: status.device.deviceId,
      );
      if (!mounted) return;
      final message = command.status == CommandStatus.success
          ? 'Telemetri terbaru ${status.device.deviceId} berhasil diterima.'
          : 'Permintaan tarik telemetri dikirim (${command.commandId}).';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
      if (command.status == CommandStatus.success) {
        unawaited(_load(showSpinner: false));
      }
    } on ApiException catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err.message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Gagal mengirim permintaan tarik telemetri.'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _requestingTelemetry = false);
      }
    }
  }

  void _openDetail(DeviceStatus status) {
    final encoded = Uri.encodeComponent(status.device.deviceId);
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push('/nodes/$encoded');
    }
  }

  void _openSettings() {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push('/settings');
    }
  }

  void _askAssistant(DeviceStatus status) {
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    final bat = status.deviceTelemetry?.batteryPercentage;
    final batText = bat != null ? ', baterai $bat%' : '';
    final prompt =
        'Analisis kondisi node ${status.device.deviceId} (${status.device.displayName}) '
        'yang saat ini berstatus ${status.connection.label} dengan risiko ${status.riskLevel.label}$batText.';
    final ts = DateTime.now().microsecondsSinceEpoch.toString();
    router.go(
      Uri(
        path: '/assistant',
        queryParameters: {'prompt': prompt, 'ts': ts},
      ).toString(),
    );
  }

  LatLng get _initialCenter {
    final located = _locatedStatuses;
    if (located.isEmpty) return _defaultCenter;
    final latitude =
        located
            .map((status) => status.device.latitude!)
            .reduce((a, b) => a + b) /
        located.length;
    final longitude =
        located
            .map((status) => status.device.longitude!)
            .reduce((a, b) => a + b) /
        located.length;
    return LatLng(latitude, longitude);
  }

  double get _initialZoom => _locatedStatuses.isEmpty ? _defaultZoom : 7;

  @override
  Widget build(BuildContext context) {
    final visible = _visibleStatuses;
    final located = _locatedStatuses;
    final online = _statuses
        .where((status) => status.connection == DeviceConnection.online)
        .length;
    final isDarkMap = _darkMapOverride ?? context.isDarkMode;
    final labelsVisible = _labelOverride ?? _zoomAutoLabels;
    final auth = _maybeRead<AuthController>();
    final canOperate = auth?.canOperate ?? false;
    final hasCommandRepo = _maybeRead<CommandRepository>() != null;

    final selectedIndex = _selected == null
        ? -1
        : visible.indexWhere(
            (s) => s.device.deviceId == _selected!.device.deviceId,
          );

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _initialCenter,
                initialZoom: _initialZoom,
                minZoom: 4,
                maxZoom: 18,
                backgroundColor:
                    isDarkMap ? const Color(0xFF1A1B18) : context.appBackground,
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
                onMapReady: _handleMapReady,
                onPositionChanged: _handlePositionChanged,
                onTap: (_, _) {
                  if (_selected != null) {
                    _clearSelection();
                  }
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.firefreeforest',
                  maxNativeZoom: 19,
                  tileBuilder: isDarkMap
                      ? (context, tileWidget, tile) => ColorFiltered(
                          colorFilter: const ColorFilter.matrix(_darkTileMatrix),
                          child: tileWidget,
                        )
                      : null,
                ),
                if (located.isNotEmpty)
                  CircleLayer(
                    circles: located.map((status) {
                      final isSelected =
                          _selected?.device.deviceId == status.device.deviceId;
                      final offline =
                          status.connection == DeviceConnection.offline;
                      final color = offline
                          ? context.appTextMuted
                          : status.riskLevel.color;
                      final isAlert =
                          !offline &&
                          (status.riskLevel == RiskLevel.bahaya ||
                              status.riskLevel == RiskLevel.darurat ||
                              status.riskLevel == RiskLevel.waspada);
                      return CircleMarker(
                        point: LatLng(
                          status.device.latitude!,
                          status.device.longitude!,
                        ),
                        radius: isSelected
                            ? 34
                            : (isAlert ? 25 : 17),
                        color: color.withValues(
                          alpha: isSelected ? 0.16 : (isAlert ? 0.11 : 0.06),
                        ),
                        borderColor: color.withValues(
                          alpha: isSelected ? 0.45 : (isAlert ? 0.28 : 0.14),
                        ),
                        borderStrokeWidth: isSelected ? 1.5 : 1,
                      );
                    }).toList(),
                  ),
                MarkerLayer(
                  markers: located.map((status) {
                    final isSelected =
                        _selected?.device.deviceId == status.device.deviceId;
                    return Marker(
                      point: LatLng(
                        status.device.latitude!,
                        status.device.longitude!,
                      ),
                      width: 96,
                      height: 68,
                      alignment: Alignment.center,
                      child: _MapMarker(
                        status: status,
                        selected: isSelected,
                        showLabel: labelsVisible || isSelected,
                        onTap: () => _focusNode(status),
                      ),
                    );
                  }).toList(),
                ),
                RichAttributionWidget(
                  alignment: AttributionAlignment.bottomLeft,
                  attributions: [
                    TextSourceAttribution(
                      'OpenStreetMap contributors',
                      prependCopyright: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_loading && _statuses.isEmpty)
            const Center(child: CircularProgressIndicator()),
          // Floating right-side map controls (kept beneath top bar and sheets)
          Positioned(
            right: AppSpacing.md,
            top: MediaQuery.paddingOf(context).top + (_showSearch ? 184 : 132),
            child: _FloatingMapControls(
              labelsVisible: labelsVisible,
              isDarkMap: isDarkMap,
              onZoomIn: () => _zoomBy(1.2),
              onZoomOut: () => _zoomBy(-1.2),
              onCenterMap: _fitNodes,
              onToggleLabels: () {
                setState(() {
                  _labelOverride = !labelsVisible;
                });
              },
              onToggleDarkMap: () {
                setState(() {
                  _darkMapOverride = !isDarkMap;
                });
              },
            ),
          ),
          Positioned(
            left: AppSpacing.lg,
            right: AppSpacing.lg,
            top: 0,
            child: SafeArea(
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: AppSpacing.sm),
                  _TopBar(
                    total: _statuses.length,
                    online: online,
                    searchOpen: _showSearch,
                    onToggleSearch: _toggleSearch,
                    onSettings: _openSettings,
                    onRefresh: () => _load(showSpinner: false),
                  ),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: _showSearch
                        ? Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.xs),
                            child: _MapSearchField(
                              controller: _searchController,
                              query: _searchQuery,
                              onChanged: _updateSearch,
                              onClear: () {
                                _searchController.clear();
                                _updateSearch('');
                              },
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    _StatusErrorBanner(
                      message: _error!,
                      onRetry: () => _load(),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.xs),
                  _FilterBar(
                    selected: _filter,
                    counts: {
                      for (final filter in _StatusFilter.values)
                        filter: _countFor(filter),
                    },
                    onSelect: _setFilter,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _MapLegendToggle(
                    expanded: _legendExpanded,
                    onToggle: () =>
                        setState(() => _legendExpanded = !_legendExpanded),
                  ),
                ],
              ),
            ),
          ),
          if (_selected == null)
            DraggableScrollableSheet(
              controller: _sheetController,
              initialChildSize: _sheetCollapsed,
              minChildSize: 0.16,
              maxChildSize: 0.72,
              snap: true,
              snapSizes: const [0.16, _sheetCollapsed, 0.72],
              builder: (context, scrollController) {
                return _StatusSheet(
                  scrollController: scrollController,
                  statuses: visible,
                  total: _statuses.length,
                  online: visible
                      .where(
                        (status) =>
                            status.connection == DeviceConnection.online,
                      )
                      .length,
                  filter: _filter,
                  searchQuery: _searchQuery,
                  loading: _loading,
                  error: _error,
                  onSelect: _focusNode,
                  onResetFilter: () {
                    setState(() {
                      _filter = _StatusFilter.all;
                      _searchQuery = '';
                      _searchController.clear();
                    });
                    _animateSheet(_sheetCollapsed);
                    if (_locatedStatuses.isNotEmpty) {
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => _fitNodes(),
                      );
                    }
                  },
                );
              },
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: _selected == null,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  final slide = Tween<Offset>(
                    begin: const Offset(0, 0.12),
                    end: Offset.zero,
                  ).animate(animation);
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(position: slide, child: child),
                  );
                },
                child: _selected == null
                    ? const SizedBox.shrink(key: ValueKey('no-selected-node'))
                    : _SelectedNodePanel(
                        key: ValueKey(
                          '${_selected!.device.deviceId}_$_selectionSeq',
                        ),
                        status: _selected!,
                        selectedIndex: selectedIndex,
                        visibleCount: visible.length,
                        total: _statuses.length,
                        canOperate: canOperate && hasCommandRepo,
                        requestingTelemetry: _requestingTelemetry,
                        onPrevious: visible.length > 1
                            ? () => _selectRelative(-1)
                            : null,
                        onNext: visible.length > 1
                            ? () => _selectRelative(1)
                            : null,
                        onOpenDetail: () => _openDetail(_selected!),
                        onRequestTelemetry: () =>
                            _requestTelemetryRefresh(_selected!),
                        onAskAssistant: () => _askAssistant(_selected!),
                        onClearSelection: _clearSelection,
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.total,
    required this.online,
    required this.searchOpen,
    required this.onToggleSearch,
    required this.onSettings,
    required this.onRefresh,
  });

  final int total;
  final int online;
  final bool searchOpen;
  final VoidCallback onToggleSearch;
  final VoidCallback onSettings;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.xs,
        AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: context.appSurface.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: context.appBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const AppLogo(size: 34),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Fire Free Forest',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  '$total node · $online online · ${AppConfig.regionLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 10.5,
                    color: context.appTextMuted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onToggleSearch,
            tooltip: 'Cari node',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
              size: 20,
              color: searchOpen ? AppColors.primary : context.appTextPrimary,
            ),
          ),
          IconButton(
            onPressed: onRefresh,
            tooltip: 'Muat ulang',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
          IconButton(
            onPressed: onSettings,
            tooltip: 'Pengaturan',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.settings_outlined, size: 20),
          ),
        ],
      ),
    );
  }
}

class _MapSearchField extends StatelessWidget {
  const _MapSearchField({
    required this.controller,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: context.appBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x10000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Cari ID, nama, atau lokasi node...',
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: 10,
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 18,
            color: context.appTextMuted,
          ),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  onPressed: onClear,
                  tooltip: 'Hapus pencarian',
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
        ),
      ),
    );
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.selected,
    required this.counts,
    required this.onSelect,
  });

  final _StatusFilter selected;
  final Map<_StatusFilter, int> counts;
  final ValueChanged<_StatusFilter> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: context.appSurface.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: context.appBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x12000000),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          for (final filter in _StatusFilter.values)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _FilterChip(
                  filter: filter,
                  count: counts[filter] ?? 0,
                  selected: selected == filter,
                  onTap: () => onSelect(filter),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.filter,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final _StatusFilter filter;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = filter.color(context);

    return Semantics(
      button: true,
      selected: selected,
      label: 'Filter ${filter.label}, $count node',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
            border: selected
                ? Border.all(color: color.withValues(alpha: 0.42))
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                filter.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? color : context.appTextSecondary,
                ),
              ),
              Text(
                '$count',
                maxLines: 1,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? color : context.appTextMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatingMapControls extends StatelessWidget {
  const _FloatingMapControls({
    required this.labelsVisible,
    required this.isDarkMap,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onCenterMap,
    required this.onToggleLabels,
    required this.onToggleDarkMap,
  });

  final bool labelsVisible;
  final bool isDarkMap;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onCenterMap;
  final VoidCallback onToggleLabels;
  final VoidCallback onToggleDarkMap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(color: context.appBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x18000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ControlIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Perbesar peta',
            onPressed: onZoomIn,
          ),
          Divider(height: 1, thickness: 1, color: context.appBorder),
          _ControlIconButton(
            icon: Icons.remove_rounded,
            tooltip: 'Perkecil peta',
            onPressed: onZoomOut,
          ),
          Divider(height: 1, thickness: 1, color: context.appBorder),
          _ControlIconButton(
            icon: Icons.my_location_rounded,
            tooltip: 'Pusatkan peta',
            onPressed: onCenterMap,
          ),
          Divider(height: 1, thickness: 1, color: context.appBorder),
          _ControlIconButton(
            icon: labelsVisible
                ? Icons.label_rounded
                : Icons.label_outline_rounded,
            tooltip: 'Tampilkan atau sembunyikan label node',
            active: labelsVisible,
            onPressed: onToggleLabels,
          ),
          Divider(height: 1, thickness: 1, color: context.appBorder),
          _ControlIconButton(
            icon: isDarkMap
                ? Icons.light_mode_outlined
                : Icons.dark_mode_outlined,
            tooltip: 'Ubah mode warna peta',
            active: isDarkMap,
            onPressed: onToggleDarkMap,
          ),
        ],
      ),
    );
  }
}

class _ControlIconButton extends StatelessWidget {
  const _ControlIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      padding: EdgeInsets.zero,
      icon: Icon(
        icon,
        size: 19,
        color: active ? AppColors.primary : context.appTextPrimary,
      ),
    );
  }
}

class _MapLegendToggle extends StatelessWidget {
  const _MapLegendToggle({
    required this.expanded,
    required this.onToggle,
  });

  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appSurface.withValues(alpha: 0.94),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        side: BorderSide(color: context.appBorder.withValues(alpha: 0.85)),
      ),
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: 5,
            ),
            child: expanded
                ? Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const _LegendItem(
                        color: AppColors.success,
                        label: 'Normal',
                      ),
                      const _LegendItem(
                        color: AppColors.warning,
                        label: 'Waspada',
                      ),
                      const _LegendItem(
                        color: AppColors.danger,
                        label: 'Bahaya',
                      ),
                      const _LegendItem(
                        color: AppColors.emergency,
                        label: 'Darurat',
                      ),
                      _LegendItem(
                        color: context.appTextMuted,
                        label: 'Offline',
                      ),
                      Icon(
                        Icons.expand_less_rounded,
                        size: 14,
                        color: context.appTextMuted,
                      ),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const _LegendDot(color: AppColors.success),
                      const SizedBox(width: 3),
                      const _LegendDot(color: AppColors.warning),
                      const SizedBox(width: 3),
                      const _LegendDot(color: AppColors.danger),
                      const SizedBox(width: 6),
                      Text(
                        'Legenda',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: context.appTextSecondary,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 14,
                        color: context.appTextMuted,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _LegendDot(color: color),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w500,
            color: context.appTextSecondary,
          ),
        ),
      ],
    );
  }
}

class _MapMarker extends StatelessWidget {
  const _MapMarker({
    required this.status,
    required this.selected,
    required this.showLabel,
    required this.onTap,
  });

  final DeviceStatus status;
  final bool selected;
  final bool showLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final offline = status.connection == DeviceConnection.offline;
    final color = offline ? context.appTextMuted : status.riskLevel.color;
    final hasFlame = !offline && (status.fire?.flameDetected ?? false);
    final isBatteryLow = status.deviceTelemetry?.isBatteryLow ?? false;
    final coreSize = selected ? 34.0 : 28.0;

    return Semantics(
      button: true,
      selected: selected,
      label:
          '${status.device.deviceId}, ${status.connection.label}, '
          '${status.riskLevel.label}',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 44,
              height: 42,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    width: selected ? 42 : 34,
                    height: selected ? 42 : 34,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: selected ? 0.24 : 0.14),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color.withValues(alpha: selected ? 0.92 : 0.45),
                        width: selected ? 2.2 : 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: color.withValues(alpha: selected ? 0.36 : 0.16),
                          blurRadius: selected ? 14 : 6,
                          spreadRadius: selected ? 2 : 0,
                        ),
                      ],
                    ),
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        width: coreSize * 0.68,
                        height: coreSize * 0.68,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          offline
                              ? Icons.wifi_off_rounded
                              : hasFlame
                              ? Icons.local_fire_department_rounded
                              : status.riskLevel.icon,
                          size: selected ? 14 : 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 1,
                    top: 1,
                    child: _ConnectionBadge(
                      online: !offline,
                      color: offline ? context.appTextMuted : AppColors.success,
                    ),
                  ),
                  if (hasFlame || isBatteryLow)
                    Positioned(
                      left: 1,
                      top: 1,
                      child: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: hasFlame
                              ? AppColors.danger
                              : AppColors.warning,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.appSurface,
                            width: 1.6,
                          ),
                        ),
                        child: Icon(
                          hasFlame
                              ? Icons.whatshot_rounded
                              : Icons.battery_alert_rounded,
                          size: 8,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (showLabel) ...[
              const SizedBox(height: 2),
              Container(
                constraints: const BoxConstraints(maxWidth: 92),
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? color
                      : context.appSurface.withValues(alpha: 0.96),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
                  border: Border.all(
                    color: color.withValues(alpha: selected ? 1.0 : 0.35),
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x16000000),
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Text(
                  status.device.deviceId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : color,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ConnectionBadge extends StatelessWidget {
  const _ConnectionBadge({required this.online, required this.color});

  final bool online;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: context.appSurface, width: 1.8),
      ),
      child: Icon(
        online ? Icons.check_rounded : Icons.remove_rounded,
        size: 8,
        color: Colors.white,
      ),
    );
  }
}

class _StatusSheet extends StatelessWidget {
  const _StatusSheet({
    required this.scrollController,
    required this.statuses,
    required this.total,
    required this.online,
    required this.filter,
    required this.searchQuery,
    required this.loading,
    required this.error,
    required this.onSelect,
    required this.onResetFilter,
  });

  final ScrollController scrollController;
  final List<DeviceStatus> statuses;
  final int total;
  final int online;
  final _StatusFilter filter;
  final String searchQuery;
  final bool loading;
  final String? error;
  final ValueChanged<DeviceStatus> onSelect;
  final VoidCallback onResetFilter;

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppSpacing.radiusLg),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x24000000),
            blurRadius: 22,
            offset: Offset(0, -6),
          ),
        ],
      ),
      child: ListView(
        controller: scrollController,
        padding: EdgeInsets.zero,
        children: [
          const SizedBox(height: AppSpacing.sm),
          Center(
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: context.appBorder,
                borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.lg,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'STATUS WILAYAH',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(
                      child: Text(
                        filter == _StatusFilter.all &&
                                searchQuery.trim().isEmpty
                            ? '${statuses.length} node'
                            : '${filter.label} · ${statuses.length}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontSize: 10.5,
                          color: context.appTextMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                _SummaryBody(
                  statuses: statuses,
                  total: total,
                  online: online,
                  filter: filter,
                  searchQuery: searchQuery,
                  loading: loading,
                  error: error,
                  onSelect: onSelect,
                  onResetFilter: onResetFilter,
                ),
                SizedBox(height: bottomInset + AppSpacing.lg),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryBody extends StatelessWidget {
  const _SummaryBody({
    required this.statuses,
    required this.total,
    required this.online,
    required this.filter,
    required this.searchQuery,
    required this.loading,
    required this.error,
    required this.onSelect,
    required this.onResetFilter,
  });

  final List<DeviceStatus> statuses;
  final int total;
  final int online;
  final _StatusFilter filter;
  final String searchQuery;
  final bool loading;
  final String? error;
  final ValueChanged<DeviceStatus> onSelect;
  final VoidCallback onResetFilter;

  @override
  Widget build(BuildContext context) {
    final hasSearch = searchQuery.trim().isNotEmpty;
    final headline = statuses.isEmpty
        ? loading
              ? 'Memuat node...'
              : error != null
              ? 'Status belum termuat'
              : total == 0
              ? 'Belum ada node'
              : 'Tidak ada node cocok'
        : '${statuses.length} node · $online online';
    final hint = loading
        ? 'Menyiapkan status node...'
        : error != null
        ? 'Periksa koneksi lalu muat ulang status wilayah.'
        : statuses.isEmpty
        ? (total == 0
              ? 'Tambahkan node melalui menu Node untuk mulai memantau.'
              : 'Ubah filter atau kata kunci pencarian untuk melihat node lain.')
        : (filter == _StatusFilter.all && !hasSearch)
        ? 'Ketuk penanda peta atau node di bawah untuk fokus & aksi cepat.'
        : 'Menampilkan ${statuses.length} dari $total node.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                headline,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            if (statuses.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: context.appSuccessSoft,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
                ),
                child: Text(
                  '$online online',
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.success,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          hint,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 11.5,
            color: context.appTextMuted,
          ),
        ),
        if (statuses.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: statuses.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
              itemBuilder: (context, index) {
                final status = statuses[index];
                return _NodeChip(status: status, onTap: () => onSelect(status));
              },
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: Text(
                  'DAFTAR NODE',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  'Urut risiko',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 10.5,
                    color: context.appTextMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          for (var index = 0; index < statuses.length; index++) ...[
            _NodeRow(
              status: statuses[index],
              onTap: () => onSelect(statuses[index]),
            ),
            if (index != statuses.length - 1)
              Divider(height: 1, color: context.appBorder),
          ],
        ] else if ((filter != _StatusFilter.all || hasSearch) &&
            total > 0 &&
            !loading) ...[
          const SizedBox(height: AppSpacing.md),
          _FilterEmpty(onReset: onResetFilter),
        ],
      ],
    );
  }
}

class _FilterEmpty extends StatelessWidget {
  const _FilterEmpty({required this.onReset});

  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: context.appBorder),
      ),
      child: Row(
        children: [
          Icon(
            Icons.filter_alt_off_outlined,
            size: 18,
            color: context.appTextMuted,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Tidak ada node yang cocok dengan filter atau pencarian ini.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 11.5,
                color: context.appTextSecondary,
              ),
            ),
          ),
          TextButton(onPressed: onReset, child: const Text('Reset')),
        ],
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({required this.status, required this.onTap});

  final DeviceStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final device = status.device;
    final offline = status.connection == DeviceConnection.offline;
    final color = offline ? context.appTextMuted : status.riskLevel.color;
    final fire = status.fire;
    final smoke = fire?.smokeLevel;
    final battery = status.deviceTelemetry?.batteryPercentage;
    final isBatteryLow = status.deviceTelemetry?.isBatteryLow ?? false;
    final lastSeen = status.lastTelemetryAt ?? status.lastSeenAt;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                  border: Border.all(color: color.withValues(alpha: 0.25)),
                ),
                child: Icon(
                  offline ? Icons.wifi_off_rounded : status.riskLevel.icon,
                  size: 17,
                  color: color,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${device.deviceId} · ${device.displayName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: context.appTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${device.locationLabel} · ${offline ? 'Offline' : '${status.connection.label} · ${status.riskLevel.label}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color: offline ? context.appTextMuted : color,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          relativeTime(lastSeen),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontSize: 10,
                            color: context.appTextMuted,
                          ),
                        ),
                        if (battery != null)
                          Text(
                            '· Baterai $battery%',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: isBatteryLow
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: isBatteryLow
                                  ? AppColors.warning
                                  : context.appTextMuted,
                            ),
                          ),
                        if (!device.hasLocation)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: context.appSurfaceAlt,
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusPill,
                              ),
                              border: Border.all(color: context.appBorder),
                            ),
                            child: Text(
                              'Tanpa GPS',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: context.appTextMuted,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    smoke == null ? '--' : '$smoke',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color:
                          smoke != null && smoke >= AppConfig.smokeThresholdAdc
                          ? AppColors.danger
                          : context.appTextPrimary,
                    ),
                  ),
                  Text(
                    'ADC',
                    style: TextStyle(
                      fontSize: 9.5,
                      color: context.appTextMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: AppSpacing.xs),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: context.appTextMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectedNodePanel extends StatelessWidget {
  const _SelectedNodePanel({
    super.key,
    required this.status,
    required this.selectedIndex,
    required this.visibleCount,
    required this.total,
    required this.canOperate,
    required this.requestingTelemetry,
    required this.onPrevious,
    required this.onNext,
    required this.onOpenDetail,
    required this.onRequestTelemetry,
    required this.onAskAssistant,
    required this.onClearSelection,
  });

  final DeviceStatus status;
  final int selectedIndex;
  final int visibleCount;
  final int total;
  final bool canOperate;
  final bool requestingTelemetry;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onOpenDetail;
  final VoidCallback onRequestTelemetry;
  final VoidCallback onAskAssistant;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;

    return GestureDetector(
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) > 260) {
          onClearSelection();
        }
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          decoration: BoxDecoration(
            color: context.appSurface,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppSpacing.radiusLg),
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x24000000),
                blurRadius: 22,
                offset: Offset(0, -6),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: context.appBorder,
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusPill,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                'NODE TERPILIH',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            ),
                            if (selectedIndex >= 0 && visibleCount > 1) ...[
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                '${selectedIndex + 1}/$visibleCount',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: context.appTextMuted,
                                    ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (onPrevious != null && onNext != null) ...[
                        IconButton(
                          onPressed: onPrevious,
                          tooltip: 'Node sebelumnya',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 30,
                          ),
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.chevron_left_rounded, size: 20),
                        ),
                        IconButton(
                          onPressed: onNext,
                          tooltip: 'Node berikutnya',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 30,
                          ),
                          padding: EdgeInsets.zero,
                          icon: const Icon(
                            Icons.chevron_right_rounded,
                            size: 20,
                          ),
                        ),
                      ] else
                        Text(
                          '$total node',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontSize: 10.5,
                            color: context.appTextMuted,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _SelectedBody(
                    status: status,
                    canOperate: canOperate,
                    requestingTelemetry: requestingTelemetry,
                    onOpenDetail: onOpenDetail,
                    onRequestTelemetry: onRequestTelemetry,
                    onAskAssistant: onAskAssistant,
                    onClearSelection: onClearSelection,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectedBody extends StatelessWidget {
  const _SelectedBody({
    required this.status,
    required this.canOperate,
    required this.requestingTelemetry,
    required this.onOpenDetail,
    required this.onRequestTelemetry,
    required this.onAskAssistant,
    required this.onClearSelection,
  });

  final DeviceStatus status;
  final bool canOperate;
  final bool requestingTelemetry;
  final VoidCallback onOpenDetail;
  final VoidCallback onRequestTelemetry;
  final VoidCallback onAskAssistant;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context) {
    final device = status.device;
    final offline = status.connection == DeviceConnection.offline;
    final risk = offline ? RiskLevel.unknown : status.riskLevel;
    final color = offline ? context.appTextMuted : risk.color;
    final fire = status.fire;
    final smoke = fire?.smokeLevel;
    final hasFlame = !offline && (fire?.flameDetected ?? false);
    final pumpOn = !offline && (fire?.pump ?? false);
    final devTel = status.deviceTelemetry;
    final isBatteryLow = devTel?.isBatteryLow ?? false;
    final lastSeen = status.lastTelemetryAt ?? status.lastSeenAt;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '${device.deviceId} · ${device.displayName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              onPressed: onClearSelection,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              tooltip: 'Tutup',
            ),
          ],
        ),
        Text(
          device.locationLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 11.5,
            color: context.appTextSecondary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusPill(
              label: offline ? 'Offline' : 'Online',
              color: offline ? context.appTextMuted : AppColors.success,
              icon: offline ? Icons.wifi_off_rounded : Icons.wifi_rounded,
            ),
            _StatusPill(label: risk.label, color: color, icon: risk.icon),
            if (hasFlame)
              const _StatusPill(
                label: 'Api aktif',
                color: AppColors.danger,
                icon: Icons.local_fire_department_rounded,
              ),
            if (pumpOn)
              const _StatusPill(
                label: 'Pompa ON',
                color: AppColors.primary,
                icon: Icons.water_drop_rounded,
              ),
            if (isBatteryLow)
              const _StatusPill(
                label: 'Baterai lemah',
                color: AppColors.warning,
                icon: Icons.battery_alert_rounded,
              ),
            if (!device.hasLocation)
              _StatusPill(
                label: 'Tanpa GPS',
                color: context.appTextMuted,
                icon: Icons.location_off_outlined,
              ),
            Text(
              relativeTime(lastSeen),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 10.5,
                color: context.appTextMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: context.appSurfaceAlt,
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            border: Border.all(color: context.appBorder),
          ),
          child: Wrap(
            spacing: AppSpacing.lg,
            runSpacing: AppSpacing.sm,
            children: [
              _MiniMetric(
                label: 'ASAP',
                value: smoke == null ? '--' : '$smoke',
                suffix: 'ADC',
                highlightColor:
                    smoke != null && smoke >= AppConfig.smokeThresholdAdc
                    ? AppColors.danger
                    : null,
              ),
              _MiniMetric(
                label: 'SUHU',
                value:
                    status.environment?.temperature?.toStringAsFixed(1) ?? '--',
                suffix: '°C',
              ),
              _MiniMetric(
                label: 'TANAH',
                value:
                    status.environment?.soilMoisture.toStringAsFixed(0) ?? '--',
                suffix: 'ADC',
              ),
              if (devTel?.batteryPercentage != null)
                _MiniMetric(
                  label: 'BATERAI',
                  value: '${devTel!.batteryPercentage}',
                  suffix: '%',
                  highlightColor: isBatteryLow ? AppColors.warning : null,
                ),
              if (devTel?.wifiRssi != null)
                _MiniMetric(
                  label: 'WI-FI',
                  value: '${devTel!.wifiRssi}',
                  suffix: 'dBm',
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            if (canOperate) ...[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed:
                      offline || requestingTelemetry ? null : onRequestTelemetry,
                  icon: requestingTelemetry
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded, size: 17),
                  label: const Text(
                    'Tarik telemetri',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
            ],
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onAskAssistant,
                icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                label: const Text(
                  'Tanya AI',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onOpenDetail,
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            label: const Text('Buka detail node'),
          ),
        ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.color,
    required this.icon,
  });

  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _NodeChip extends StatelessWidget {
  const _NodeChip({required this.status, required this.onTap});

  final DeviceStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final offline = status.connection == DeviceConnection.offline;
    final color = offline ? context.appTextMuted : status.riskLevel.color;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 7,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.09),
          borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(
              status.device.deviceId,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
            if (offline) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.wifi_off_rounded,
                size: 11,
                color: context.appTextMuted,
              ),
            ],
            if (!status.device.hasLocation) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.location_off_outlined,
                size: 12,
                color: context.appTextMuted,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric({
    required this.label,
    required this.value,
    required this.suffix,
    this.highlightColor,
  });

  final String label;
  final String value;
  final String suffix;
  final Color? highlightColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              value,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: highlightColor,
              ),
            ),
            const SizedBox(width: 3),
            Text(
              suffix,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 10,
                color: context.appTextMuted,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatusErrorBanner extends StatelessWidget {
  const _StatusErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: context.appWarningSoft,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: context.appTextPrimary,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Ulangi')),
        ],
      ),
    );
  }
}
