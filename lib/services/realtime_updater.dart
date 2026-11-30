import '../core/utils/json_utils.dart';
import '../models/device.dart';
import '../models/device_status.dart';
import '../models/realtime_event.dart';
import '../models/telemetry.dart';

DeviceStatus applyRealtimeToStatus(DeviceStatus current, RealtimeEvent event) {
  switch (event.type) {
    case RealtimeTypes.telemetryEnvironment:
      final payload = event.telemetry;
      if (payload.isEmpty) return current;
      final environment = TelemetryEnvironment.fromJson(payload);
      final incomingTime =
          environment.receivedAt ?? environment.recordedAt ?? event.timestamp;
      final currentTime =
          current.environment?.receivedAt ?? current.environment?.recordedAt;
      final acceptReading = _isNewerOrEqual(currentTime, incomingTime);
      return current.copyWith(
        connection: DeviceConnection.online,
        environment: acceptReading ? environment : current.environment,
        lastSeenAt: _latest(current.lastSeenAt, incomingTime),
      );

    case RealtimeTypes.telemetryFire:
      final payload = event.telemetry;
      if (payload.isEmpty) return current;
      final fire = TelemetryFire.fromJson(payload);
      final incomingTime =
          fire.receivedAt ?? fire.recordedAt ?? event.timestamp;
      final currentTime = current.fire?.receivedAt ?? current.fire?.recordedAt;
      final acceptReading = _isNewerOrEqual(currentTime, incomingTime);
      return current.copyWith(
        connection: DeviceConnection.online,
        fire: acceptReading ? fire : current.fire,
        lastSeenAt: _latest(current.lastSeenAt, incomingTime),
      );

    case RealtimeTypes.telemetryDevice:
      final payload = event.telemetry;
      if (payload.isEmpty) return current;
      final devTel = TelemetryDevice.fromJson(payload);
      final incomingTime =
          devTel.receivedAt ?? devTel.recordedAt ?? event.timestamp;
      final currentTime =
          current.deviceTelemetry?.receivedAt ??
          current.deviceTelemetry?.recordedAt;
      final acceptReading = _isNewerOrEqual(currentTime, incomingTime);
      final updatedDevice =
          acceptReading &&
              devTel.firmwareVersion.isNotEmpty &&
              devTel.firmwareVersion != current.device.firmwareVersion
          ? current.device.copyWith(firmwareVersion: devTel.firmwareVersion)
          : current.device;
      return current.copyWith(
        device: updatedDevice,
        connection: DeviceConnection.online,
        deviceTelemetry: acceptReading ? devTel : current.deviceTelemetry,
        lastSeenAt: _latest(current.lastSeenAt, incomingTime),
      );

    case RealtimeTypes.riskUpdated:
      final rawLevel = event.data['level'];
      if (rawLevel == null) return current;
      return current.copyWith(riskLevel: RiskLevel.fromApi(rawLevel));

    case RealtimeTypes.deviceStatus:
      final rawStatus = event.data['status'];
      final rawOnline = event.data['online'];
      if (rawStatus == null && rawOnline == null) return current;

      final online =
          rawOnline == true || rawStatus?.toString().toLowerCase() == 'online';
      return current.copyWith(
        connection: online ? DeviceConnection.online : DeviceConnection.offline,
        lastSeenAt: _latest(
          current.lastSeenAt,
          parseDateTime(event.data['last_seen_at']) ??
              (online ? event.timestamp : null),
        ),
      );

    default:
      return current;
  }
}

bool _isNewerOrEqual(DateTime? current, DateTime? incoming) {
  if (current == null || incoming == null) return true;
  return !incoming.isBefore(current);
}

DateTime? _latest(DateTime? first, DateTime? second) {
  if (first == null) return second;
  if (second == null) return first;
  return second.isAfter(first) ? second : first;
}
