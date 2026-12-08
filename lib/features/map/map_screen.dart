// ignore_for_file: avoid_print

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../routes/models/gpx_route.dart';

class MapScreen extends StatefulWidget {
  final GpxRoute route;

  const MapScreen({super.key, required this.route});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  static const _platform = MethodChannel('com.example.gpx_mock_location/mock_location');
  static const _prefSpeedKey = 'simulation_speed_kmph';
  static const _prefUseTrackSpeedKey = 'use_track_speed';
  static const _prefMultiplierKey = 'speed_multiplier';

  final MapController _mapController = MapController();
  
  LatLng? _currentLocation;
  double? _currentAltitude;
  double? _currentBearing;
  int? _currentSatellites;

  Timer? _simulationTimer;
  bool _isSimulating = false;

  int _currentSegmentIndex = 0;
  double _distanceCoveredOnSegment = 0.0;
  
  double _simulationSpeedKmph = 5.0;
  double _currentSpeedKmph = 0.0;
  bool _useTrackSpeed = false;
  double _speedMultiplier = 1.0;
  bool _trackHasTimeData = false;
  DateTime? _simulationStartTime;
  Duration? _initialTrackOffset;
  Duration _currentTrackTimeOffset = Duration.zero;
  Duration _editTimeOffset = Duration.zero;
  Duration? _trackDuration;

  bool _autoCenterEnabled = true;

  final Distance _distance = const Distance();
  List<double> _cumulativeDistances = [];
  double _totalDistanceMeters = 0.0;
  double _currentDistanceMeters = 0.0;

  static String _stateKey(String routeName) => 'track_state_$routeName';

  Future<void> _loadTrackState() async {
    if (widget.route.points.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final key = _stateKey(widget.route.name);
    if (!prefs.containsKey('${key}_segmentIndex')) return;
    if (!mounted) return;

    setState(() {
      _currentSegmentIndex = prefs.getInt('${key}_segmentIndex') ?? 0;
      _distanceCoveredOnSegment =
          prefs.getDouble('${key}_distanceOnSegment') ?? 0.0;
      _currentTrackTimeOffset = Duration(
        milliseconds: prefs.getInt('${key}_trackTimeOffset') ?? 0,
      );
      _editTimeOffset = Duration(
        milliseconds: prefs.getInt('${key}_editTimeOffset') ?? 0,
      );
      final lat = prefs.getDouble('${key}_lat');
      final lon = prefs.getDouble('${key}_lon');
      if (lat != null && lon != null) {
        _currentLocation = LatLng(lat, lon);
      }
      _currentAltitude = prefs.getDouble('${key}_alt') ?? _currentAltitude;
      _currentBearing = prefs.getDouble('${key}_bearing') ?? _currentBearing;
      _currentSatellites = prefs.getInt('${key}_satellites') ?? _currentSatellites;
      if (_cumulativeDistances.isNotEmpty) {
        final safeIdx = _currentSegmentIndex.clamp(0, _cumulativeDistances.length - 1);
        _currentDistanceMeters = (_cumulativeDistances[safeIdx] + _distanceCoveredOnSegment)
            .clamp(0.0, _totalDistanceMeters);
      }
    });
  }

  Future<void> _saveTrackState() async {
    if (widget.route.points.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final key = _stateKey(widget.route.name);
    await prefs.setInt('${key}_segmentIndex', _currentSegmentIndex);
    await prefs.setDouble('${key}_distanceOnSegment', _distanceCoveredOnSegment);
    await prefs.setInt(
        '${key}_trackTimeOffset', _currentTrackTimeOffset.inMilliseconds);
    await prefs.setInt('${key}_editTimeOffset', _editTimeOffset.inMilliseconds);
    if (_currentLocation != null) {
      await prefs.setDouble('${key}_lat', _currentLocation!.latitude);
      await prefs.setDouble('${key}_lon', _currentLocation!.longitude);
    }
    if (_currentAltitude != null) await prefs.setDouble('${key}_alt', _currentAltitude!);
    if (_currentBearing != null) await prefs.setDouble('${key}_bearing', _currentBearing!);
    if (_currentSatellites != null) await prefs.setInt('${key}_satellites', _currentSatellites!);
  }

  @override
  void initState() {
    super.initState();
    _loadPreferences();

    if (widget.route.points.isNotEmpty) {
      final firstPoint = widget.route.points.first;
      _currentLocation = LatLng(firstPoint.wpt.lat ?? 0.0, firstPoint.wpt.lon ?? 0.0);
      _currentAltitude = firstPoint.wpt.ele ?? 0.0;
      _currentBearing = firstPoint.course ?? 0.0;
      _currentSatellites = firstPoint.satellites ?? 23;

      // A track has time data if all points have a non-null time.
      _trackHasTimeData = widget.route.points.every((p) => p.wpt.time != null);

      if (_trackHasTimeData) {
        final start = widget.route.points.first.wpt.time!;
        final end = widget.route.points.last.wpt.time!;
        _trackDuration = end.difference(start);
      }

      _cumulativeDistances = [0.0];
      double accDist = 0.0;
      for (int i = 0; i < widget.route.points.length - 1; i++) {
        final p1 = widget.route.points[i];
        final p2 = widget.route.points[i + 1];
        accDist += _distance(
          LatLng(p1.wpt.lat!, p1.wpt.lon!),
          LatLng(p2.wpt.lat!, p2.wpt.lon!),
        );
        _cumulativeDistances.add(accDist);
      }
      _totalDistanceMeters = accDist;

      _loadTrackState();
    }
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _simulationSpeedKmph = prefs.getDouble(_prefSpeedKey) ?? 5.0;
        _useTrackSpeed = prefs.getBool(_prefUseTrackSpeedKey) ?? false;
        _speedMultiplier = prefs.getDouble(_prefMultiplierKey) ?? 1.0;
      });
    }
  }

  Future<void> _savePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_prefSpeedKey, _simulationSpeedKmph);
    await prefs.setBool(_prefUseTrackSpeedKey, _useTrackSpeed);
    await prefs.setDouble(_prefMultiplierKey, _speedMultiplier);
  }

  @override
  void dispose() {
    _simulationTimer?.cancel();
    _saveTrackState();
    super.dispose();
  }

  void _zoomIn() {
    _mapController.move(_mapController.camera.center, _mapController.camera.zoom + 1);
  }

  void _zoomOut() {
    _mapController.move(_mapController.camera.center, _mapController.camera.zoom - 1);
  }

  void _centerMap() {
    if (!mounted) return;
    
    setState(() {
      _autoCenterEnabled = true;
    });

    if (_isSimulating && _currentLocation != null) {
      _mapController.move(_currentLocation!, _mapController.camera.zoom);
    } else if (widget.route.points.isNotEmpty) {
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(widget.route.points.map((p) => LatLng(p.wpt.lat!, p.wpt.lon!)).toList()),
          padding: const EdgeInsets.all(50.0),
        ),
      );
    }
  }

  void _handleMapPositionChanged(MapCamera camera, bool hasGesture) {
    if (hasGesture && _autoCenterEnabled && mounted) {
      setState(() {
        _autoCenterEnabled = false;
      });
    }
  }

  Future<void> _setMockLocation(LatLng location, double speedKmph, double altitude, double bearing, int satellites) async {
    try {
      final speedMps = speedKmph * 1000 / 3600;
      print('[NATIVE_CALL] setMockLocation: lat=${location.latitude}, lon=${location.longitude}, speed=$speedMps, altitude=$altitude, bearing=$bearing, satellites=$satellites');
      await _platform.invokeMethod('setMockLocation', {
        'lat': location.latitude,
        'lon': location.longitude,
        'speed': speedMps,
        'altitude': altitude,
        'bearing': bearing,
        'satellites': satellites,
      });
    } on PlatformException catch (e) {
      print("[NATIVE] FAILED to set mock location: '${e.message}'. Check mock location app setting in Developer Options.");
    }
  }

  void _simulationTick(Timer timer) {
    if (_useTrackSpeed && _trackHasTimeData) {
      _timeBasedSimulationTick(timer);
    } else {
      _fixedSpeedSimulationTick(timer);
    }
  }

  void _timeBasedSimulationTick(Timer timer) {
    if (!mounted || _simulationStartTime == null || _initialTrackOffset == null || _trackDuration == null) {
      timer.cancel();
      return;
    }

    final elapsed = DateTime.now().difference(_simulationStartTime!);
    final scaledMs = (elapsed.inMilliseconds * _speedMultiplier).round();
    final newOffset = _initialTrackOffset! + Duration(milliseconds: scaledMs);

    if (newOffset >= _trackDuration!) {
      _simulationTimer?.cancel();
      final last = widget.route.points.last;
      final lastLocation = LatLng(last.wpt.lat!, last.wpt.lon!);
      if (mounted) {
        setState(() {
          _isSimulating = false;
          _currentTrackTimeOffset = _trackDuration!;
          _currentDistanceMeters = _totalDistanceMeters;
          _currentLocation = lastLocation;
          _currentSpeedKmph = 0.0;
          _simulationStartTime = null;
        });
      }
      _setMockLocation(lastLocation, 0, last.wpt.ele ?? 0, _currentBearing ?? 0, _currentSatellites ?? 23);
      return;
    }

    _seekToTrackTime(newOffset);
  }

  void _seekToTrackTime(Duration offset) {
    final points = widget.route.points;
    if (points.length < 2 || !_trackHasTimeData || _trackDuration == null) return;

    final clamped = Duration(
      milliseconds: offset.inMilliseconds.clamp(0, _trackDuration!.inMilliseconds),
    );
    final trackStart = points.first.wpt.time!;
    final targetTime = trackStart.add(clamped);

    int idx = 0;
    while (idx < points.length - 2 &&
        (points[idx + 1].wpt.time?.isBefore(targetTime) ?? false)) {
      idx++;
    }

    final p1 = points[idx];
    final p2 = points[idx + 1];
    final segStart = p1.wpt.time!;
    final segEnd = p2.wpt.time!;
    final segDur = segEnd.difference(segStart);

    double t = 0.0;
    if (segDur.inMilliseconds > 0) {
      t = targetTime.difference(segStart).inMilliseconds / segDur.inMilliseconds;
    }
    t = t.clamp(0.0, 1.0);

    final sp = LatLng(p1.wpt.lat!, p1.wpt.lon!);
    final ep = LatLng(p2.wpt.lat!, p2.wpt.lon!);
    final newLat = sp.latitude + (ep.latitude - sp.latitude) * t;
    final newLon = sp.longitude + (ep.longitude - sp.longitude) * t;
    final newLocation = LatLng(newLat, newLon);

    final segDistance = _distance(sp, ep);
    final segSeconds = segDur.inSeconds;
    final speedKmph = segSeconds > 0 ? (segDistance / segSeconds) * 3.6 : 0.0;

    final newAltitude = p1.wpt.ele ?? 234.0;
    final newBearing = p1.course ?? _currentBearing ?? 0.0;
    final newSatellites = p1.satellites ?? _currentSatellites ?? 23;

    final coveredOnSeg = segDistance * t;
    final currentDist = _cumulativeDistances.isNotEmpty
        ? (_cumulativeDistances[idx] + coveredOnSeg).clamp(0.0, _totalDistanceMeters)
        : 0.0;

    if (mounted) {
      setState(() {
        _currentTrackTimeOffset = clamped;
        _currentSegmentIndex = idx;
        _distanceCoveredOnSegment = coveredOnSeg;
        _currentDistanceMeters = currentDist;
        _currentLocation = newLocation;
        _currentAltitude = newAltitude;
        _currentBearing = newBearing;
        _currentSatellites = newSatellites;
        _currentSpeedKmph = speedKmph;
      });
    }

    _setMockLocation(newLocation, speedKmph, newAltitude, newBearing, newSatellites);

    if (_autoCenterEnabled) {
      _mapController.move(newLocation, _mapController.camera.zoom);
    }
  }
  void _nudgeTime(Duration delta) {
    if (_trackDuration == null) return;
    var target = _currentTrackTimeOffset + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (target > _trackDuration!) target = _trackDuration!;
    _seekToTrackTime(target);
    if (_isSimulating) {
      _initialTrackOffset = _currentTrackTimeOffset;
      _simulationStartTime = DateTime.now();
    }
  }

  void _seekToDistance(double meters) {
    final points = widget.route.points;
    if (points.length < 2 || _totalDistanceMeters <= 0) return;

    final clamped = meters.clamp(0.0, _totalDistanceMeters);

    int idx = 0;
    while (idx < points.length - 2 && _cumulativeDistances[idx + 1] < clamped) {
      idx++;
    }

    final segStartDist = _cumulativeDistances[idx];
    final segEndDist = _cumulativeDistances[idx + 1];
    final segLen = segEndDist - segStartDist;
    final coveredOnSeg = (clamped - segStartDist).clamp(0.0, segLen);

    double t = segLen > 0 ? coveredOnSeg / segLen : 0.0;
    t = t.clamp(0.0, 1.0);

    final p1 = points[idx];
    final p2 = points[idx + 1];
    final sp = LatLng(p1.wpt.lat!, p1.wpt.lon!);
    final ep = LatLng(p2.wpt.lat!, p2.wpt.lon!);

    final newLat = sp.latitude + (ep.latitude - sp.latitude) * t;
    final newLon = sp.longitude + (ep.longitude - sp.longitude) * t;
    final newLocation = LatLng(newLat, newLon);

    final newAltitude = p1.wpt.ele ?? 234.0;
    final newBearing = p1.course ?? _currentBearing ?? 0.0;
    final newSatellites = p1.satellites ?? _currentSatellites ?? 23;
    final speedKmph = _isSimulating ? _simulationSpeedKmph : 0.0;

    if (mounted) {
      setState(() {
        _currentDistanceMeters = clamped;
        _currentSegmentIndex = idx;
        _distanceCoveredOnSegment = coveredOnSeg;
        _currentLocation = newLocation;
        _currentAltitude = newAltitude;
        _currentBearing = newBearing;
        _currentSatellites = newSatellites;
      });
    }

    _setMockLocation(newLocation, speedKmph, newAltitude, newBearing, newSatellites);

    if (_autoCenterEnabled) {
      _mapController.move(newLocation, _mapController.camera.zoom);
    }
  }

  void _nudgeDistance(double deltaMeters) {
    _seekToDistance(_currentDistanceMeters + deltaMeters);
  }
  void _fixedSpeedSimulationTick(Timer timer) {
    if (!mounted) {
      timer.cancel();
      return;
    }
    
    if (_currentSegmentIndex >= widget.route.points.length - 1) {
      _simulationTimer?.cancel();
      final lastWaypoint = widget.route.points.last;
      final lastLocation = LatLng(lastWaypoint.wpt.lat!, lastWaypoint.wpt.lon!);

      if (mounted) {
        setState(() {
          _isSimulating = false;
          _currentLocation = lastLocation;
        });
      }

      _setMockLocation(
          lastLocation, 
          0,
          lastWaypoint.wpt.ele ?? 0,
          _currentBearing ?? 0,
          _currentSatellites ?? 23
      );
      return;
    }

    final speedMps = _simulationSpeedKmph * 1000 / 3600;
    final distanceThisTick = speedMps; 

    _distanceCoveredOnSegment += distanceThisTick;

    final startWaypoint = widget.route.points[_currentSegmentIndex];
    final endWaypoint = widget.route.points[_currentSegmentIndex + 1];
    final startPoint = LatLng(startWaypoint.wpt.lat!, startWaypoint.wpt.lon!);
    final endPoint = LatLng(endWaypoint.wpt.lat!, endWaypoint.wpt.lon!);
    final totalSegmentDistance = _distance(startPoint, endPoint);

    double t = totalSegmentDistance > 0 ? _distanceCoveredOnSegment / totalSegmentDistance : 1.0;

    while (t >= 1.0 && _currentSegmentIndex < widget.route.points.length - 2) {
        final coveredOnPrev = totalSegmentDistance;
        _distanceCoveredOnSegment -= coveredOnPrev;
        _currentSegmentIndex++;

        final newStartWpt = widget.route.points[_currentSegmentIndex];
        final newEndWpt = widget.route.points[_currentSegmentIndex + 1];
        final newTotalDist = _distance(LatLng(newStartWpt.wpt.lat!, newStartWpt.wpt.lon!), LatLng(newEndWpt.wpt.lat!, newEndWpt.wpt.lon!));
        t = newTotalDist > 0 ? _distanceCoveredOnSegment / newTotalDist : 1.0;
    }
    
    if (_currentSegmentIndex >= widget.route.points.length - 1) {
        final endLocation = LatLng(widget.route.points.last.wpt.lat!, widget.route.points.last.wpt.lon!);
        _setMockLocation(
            endLocation, 
            0, 
            widget.route.points.last.wpt.ele ?? 0,
            _currentBearing ?? 0,
            _currentSatellites ?? 23
        );
        _simulationTimer?.cancel();
        if (mounted) {
          setState(() {
            _currentLocation = endLocation;
            _currentDistanceMeters = _totalDistanceMeters;
            _isSimulating = false;
            _currentSpeedKmph = 0.0;
          });
        }
        return;
    }

    final currentStartWpt = widget.route.points[_currentSegmentIndex];
    final currentEndWpt = widget.route.points[_currentSegmentIndex + 1];
    
    final currentStartPoint = LatLng(currentStartWpt.wpt.lat!, currentStartWpt.wpt.lon!);
    final currentEndPoint = LatLng(currentEndWpt.wpt.lat!, currentEndWpt.wpt.lon!);
    
    final newLat = currentStartPoint.latitude + (currentEndPoint.latitude - currentStartPoint.latitude) * t;
    final newLon = currentStartPoint.longitude + (currentEndPoint.longitude - currentStartPoint.longitude) * t;
    final newLocation = LatLng(newLat, newLon);

    final newAltitude = currentStartWpt.wpt.ele ?? 234.0;
    final newBearing = currentStartWpt.course ?? _currentBearing ?? 0.0;
    final newSatellites = currentStartWpt.satellites ?? _currentSatellites ?? 23;

    if (mounted) {
      setState(() {
        _currentLocation = newLocation;
        _currentDistanceMeters = (_cumulativeDistances[_currentSegmentIndex] + _distanceCoveredOnSegment)
            .clamp(0.0, _totalDistanceMeters);
        _currentAltitude = newAltitude;
        _currentBearing = newBearing;
        _currentSatellites = newSatellites;
        _currentSpeedKmph = _simulationSpeedKmph;
      });
    }

    _setMockLocation(newLocation, _simulationSpeedKmph, newAltitude, newBearing, newSatellites);
    
    if (_autoCenterEnabled) {
      _mapController.move(newLocation, _mapController.camera.zoom);
    }
  }

  void _startStopSimulation() {
    if (widget.route.points.length < 2) return;

    if (_isSimulating) {
      // PAUSE
      _simulationTimer?.cancel();
      if (_useTrackSpeed && _trackHasTimeData && _simulationStartTime != null) {
        final elapsed = DateTime.now().difference(_simulationStartTime!);
        final scaledMs = (elapsed.inMilliseconds * _speedMultiplier).round();
        _currentTrackTimeOffset = (_initialTrackOffset ?? Duration.zero) + Duration(milliseconds: scaledMs);
        if (_trackDuration != null && _currentTrackTimeOffset > _trackDuration!) {
          _currentTrackTimeOffset = _trackDuration!;
        }
      }
      if (_currentLocation != null) {
        _setMockLocation(
          _currentLocation!,
          0,
          _currentAltitude ?? 0.0,
          _currentBearing ?? 0.0,
          _currentSatellites ?? 23,
        );
      }
      if (mounted) {
        setState(() {
          _isSimulating = false;
          _currentSpeedKmph = 0.0;
          _simulationStartTime = null;
        });
      }
    } else {
      // PLAY (продолжаем с текущей позиции, без сброса)
      if (_useTrackSpeed && _trackHasTimeData) {
        _simulationStartTime = DateTime.now();
        _initialTrackOffset = _currentTrackTimeOffset;
      }
      if (mounted) {
        setState(() {
          _isSimulating = true;
          _autoCenterEnabled = true;
        });
      }
      _simulationTimer?.cancel();
      _simulationTimer = Timer.periodic(
        const Duration(seconds: 1),
        _simulationTick,
      );
    }
  }

  void _showSpeedInputDialog() {
    final TextEditingController speedController =
        TextEditingController(text: _simulationSpeedKmph.toStringAsFixed(0));
    
    bool dialogUseTrackSpeed = _useTrackSpeed;
    double dialogMultiplier = _speedMultiplier;

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Настройки скорости'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      const Text('Скорость трека'),
                      Switch(
                        value: dialogUseTrackSpeed,
                        onChanged: _trackHasTimeData
                            ? (bool value) {
                                setDialogState(() {
                                  dialogUseTrackSpeed = value;
                                });
                              }
                            : null,
                      ),
                    ],
                  ),
                  TextField(
                    controller: speedController,
                    enabled: !dialogUseTrackSpeed,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Скорость в км/ч'),
                    autofocus: !dialogUseTrackSpeed,
                  ),
                  if (dialogUseTrackSpeed) ...[
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        const Text('Коэффициент'),
                        DropdownButton<double>(
                          value: dialogMultiplier,
                          items: List.generate(10, (i) => (i + 1).toDouble())
                              .map((v) => DropdownMenuItem<double>(
                                    value: v,
                                    child: Text('x${v.toInt()}'),
                                  ))
                              .toList(),
                          onChanged: (v) {
                            setDialogState(() {
                              dialogMultiplier = v ?? 1.0;
                            });
                          },
                        ),
                      ],
                    ),
                  ],
                ],
              ),
              actions: <Widget>[
                TextButton(
                  child: const Text('Отмена'),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                TextButton(
                  child: const Text('OK'),
                  onPressed: () {
                    final double? newSpeed = double.tryParse(speedController.text);
                    if(mounted) {
                      setState(() {
                        final wasTrackSpeed = _useTrackSpeed;
                        _useTrackSpeed = dialogUseTrackSpeed;
                        _speedMultiplier = dialogMultiplier;
                        if (!_useTrackSpeed && newSpeed != null && newSpeed > 0) {
                          _simulationSpeedKmph = newSpeed;
                        }
                        if (wasTrackSpeed && !_useTrackSpeed && _cumulativeDistances.isNotEmpty) {
                          final safeIdx = _currentSegmentIndex.clamp(0, _cumulativeDistances.length - 1);
                          double segDist = 0.0;
                          if (_currentLocation != null) {
                            final sp = LatLng(
                              widget.route.points[safeIdx].wpt.lat!,
                              widget.route.points[safeIdx].wpt.lon!,
                            );
                            segDist = _distance(sp, _currentLocation!);
                          }
                          _distanceCoveredOnSegment = segDist;
                          _currentDistanceMeters = (_cumulativeDistances[safeIdx] + segDist)
                              .clamp(0.0, _totalDistanceMeters);
                        }
                        _savePreferences();
                      });
                    }
                    Navigator.of(context).pop();
                  },
                ),
              ],
            );
          },
        );
      },
    );
  }
  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  Duration? _parseDuration(String text) {
    final parts = text.trim().split(':');
    if (parts.length == 3) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final s = int.tryParse(parts[2]);
      if (h != null && m != null && s != null && m < 60 && s < 60) {
        return Duration(hours: h, minutes: m, seconds: s);
      }
    } else if (parts.length == 2) {
      final m = int.tryParse(parts[0]);
      final s = int.tryParse(parts[1]);
      if (m != null && s != null && s < 60) {
        return Duration(minutes: m, seconds: s);
      }
    }
    return null;
  }

  void _showTimeInputDialog() {
    if (!_trackHasTimeData || _trackDuration == null) return;

    final controller = TextEditingController(
      text: _formatDuration(_editTimeOffset),
    );

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Время трека'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.datetime,
                decoration: const InputDecoration(
                  labelText: 'Время от начала (HH:MM:SS)',
                ),
              ),
              const SizedBox(height: 12),
              Text('Длительность: ${_formatDuration(_trackDuration!)}'),
            ],
          ),
          actions: [
            TextButton(
              child: const Text('Отмена'),
              onPressed: () => Navigator.of(context).pop(),
            ),
            TextButton(
              child: const Text('OK'),
              onPressed: () {
                final parsed = _parseDuration(controller.text);
                Navigator.of(context).pop();
                if (parsed == null) return;
                _editTimeOffset = parsed;
                _seekToTrackTime(parsed);
                if (_isSimulating) {
                  _initialTrackOffset = _currentTrackTimeOffset;
                  _simulationStartTime = DateTime.now();
                }
              },
            ),
          ],
        );
      },
    );
  }
  void _showDistanceInputDialog() {
    if (_totalDistanceMeters <= 0) return;

    final controller = TextEditingController(
      text: (_currentDistanceMeters / 1000).toStringAsFixed(2),
    );

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Дистанция трека'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Дистанция от начала (км)',
                ),
              ),
              const SizedBox(height: 12),
              Text('Общая длина: ${(_totalDistanceMeters / 1000).toStringAsFixed(2)} км'),
            ],
          ),
          actions: [
            TextButton(
              child: const Text('Отмена'),
              onPressed: () => Navigator.of(context).pop(),
            ),
            TextButton(
              child: const Text('OK'),
              onPressed: () {
                final parsedKm = double.tryParse(controller.text.replaceAll(',', '.'));
                Navigator.of(context).pop();
                if (parsedKm == null) return;
                _seekToDistance(parsedKm * 1000);
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final routeLatLngs = widget.route.points.map((p) => LatLng(p.wpt.lat!, p.wpt.lon!)).toList();

    String speedLabel;
    if (_isSimulating) {
      speedLabel = '${_currentSpeedKmph.toStringAsFixed(0)} км/ч';
      if (_useTrackSpeed && _speedMultiplier != 1.0) {
        speedLabel = '$speedLabel x${_speedMultiplier.toInt()}';
      }
    } else {
      if (_useTrackSpeed && _trackHasTimeData) {
        speedLabel = _speedMultiplier == 1.0 ? 'Трек' : 'Трек x${_speedMultiplier.toInt()}';
      } else {
        speedLabel = '${_simulationSpeedKmph.toStringAsFixed(0)} км/ч';
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.route.name),
        actions: [
          IconButton(
            icon: Icon(_autoCenterEnabled ? Icons.gps_fixed : Icons.gps_not_fixed),
            onPressed: _centerMap,
            tooltip: 'Центрировать',
          )
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: routeLatLngs.isNotEmpty ? routeLatLngs.first : const LatLng(51.5, -0.09),
              initialZoom: 13.0,
              onMapReady: () {
                Future.delayed(const Duration(milliseconds: 200), _centerMap);
              },
              onPositionChanged: _handleMapPositionChanged,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',
                subdomains: const ['a', 'b', 'c'],
                userAgentPackageName: 'com.example.gpx_mock_location',
              ),
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: routeLatLngs,
                    strokeWidth: 4.0,
                    color: Colors.blue,
                  ),
                ],
              ),
              if (_currentLocation != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      width: 80.0,
                      height: 80.0,
                      point: _currentLocation!,
                      child: Transform.rotate(
                        angle: (_currentBearing ?? 0) * (3.141592653589793 / 180),
                        child: Container(
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.navigation,
                            color: Colors.red,
                            size: 30.0,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            child: Row(
              children: [
                _buildPanel(
                  context,
                  label: speedLabel,
                  onTap: _showSpeedInputDialog,
                ),
                if (_trackHasTimeData && _useTrackSpeed) ...[
                  const SizedBox(width: 4),
                  _buildPanel(
                    context,
                    label: _formatDuration(_currentTrackTimeOffset),
                    onTap: _showTimeInputDialog,
                  ),
                  if (_totalDistanceMeters > 0) ...[
                    const SizedBox(width: 4),
                    _buildPanel(
                      context,
                      label: '${(_currentDistanceMeters / 1000).toStringAsFixed(2)} км',
                      onTap: () {},
                    ),
                  ],
                ] else if (_totalDistanceMeters > 0) ...[
                  const SizedBox(width: 4),
                  _buildPanel(
                    context,
                    label: '${(_currentDistanceMeters / 1000).toStringAsFixed(2)} км',
                    onTap: _showDistanceInputDialog,
                  ),
                ],
              ],
            ),
          ),
          if ((_trackHasTimeData && _useTrackSpeed && _trackDuration != null) ||
              (!(_trackHasTimeData && _useTrackSpeed) && _totalDistanceMeters > 0))
            Positioned(
              right: 0,
              top: 0,
              bottom: 210,
              width: 48,
              child: Column(
                children: [
                  IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: () {
                      if (_trackHasTimeData && _useTrackSpeed) {
                        _nudgeTime(const Duration(minutes: 1));
                      } else {
                        _nudgeDistance(100.0);
                      }
                    },
                  ),
                  Expanded(
                    child: RotatedBox(
                      quarterTurns: 3,
                      child: Slider(
                        value: (_trackHasTimeData && _useTrackSpeed)
                            ? _currentTrackTimeOffset.inMilliseconds
                                .toDouble()
                                .clamp(0, _trackDuration!.inMilliseconds.toDouble())
                            : _currentDistanceMeters.clamp(0.0, _totalDistanceMeters),
                        min: 0,
                        max: (_trackHasTimeData && _useTrackSpeed)
                            ? _trackDuration!.inMilliseconds.toDouble()
                            : _totalDistanceMeters,
                        onChanged: (v) {
                          if (_trackHasTimeData && _useTrackSpeed) {
                            final newOffset = Duration(milliseconds: v.round());
                            _seekToTrackTime(newOffset);
                            if (_isSimulating) {
                              _initialTrackOffset = _currentTrackTimeOffset;
                              _simulationStartTime = DateTime.now();
                            }
                          } else {
                            _seekToDistance(v);
                          }
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.remove),
                    onPressed: () {
                      if (_trackHasTimeData && _useTrackSpeed) {
                        _nudgeTime(const Duration(minutes: -1));
                      } else {
                        _nudgeDistance(-100.0);
                      }
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          FloatingActionButton(
            heroTag: "btn_simulation",
            onPressed: _startStopSimulation,
            tooltip: _isSimulating ? 'Пауза' : 'Старт',
            child: Icon(_isSimulating ? Icons.pause : Icons.play_arrow),
          ),
          const SizedBox(height: 10),
          FloatingActionButton(
            heroTag: "btn_zoom_in",
            onPressed: _zoomIn,
            tooltip: 'Приблизить',
            child: const Icon(Icons.add),
          ),
          const SizedBox(height: 10),
          FloatingActionButton(
            heroTag: "btn_zoom_out",
            onPressed: _zoomOut,
            tooltip: 'Отдалить',
            child: const Icon(Icons.remove),
          ),
        ],
      ),
    );
  }

  Widget _buildPanel(BuildContext context, {required String label, required VoidCallback onTap}) {
    return Material(
      color: Colors.white.withAlpha(64),
      elevation: 0.0,
      borderRadius: BorderRadius.circular(8.0),
      child: InkWell(
        borderRadius: BorderRadius.circular(8.0),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }

}
