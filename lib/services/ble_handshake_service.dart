import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';

import 'proximity_service.dart';

class BLEHandshakeService implements ProximityService {
  final String role;

  // Null means the shared journey is not ready for pickup.
  final String? Function() eligibleRider;
  final String tripToken;

  BLEHandshakeService({required this.role, required this.eligibleRider,
    required this.tripToken});

  String _payloadFor(String riderToken) =>
      '$tripToken:${riderToken == 'R-001' ? '1' : '2'}';

  // Bluetooth managers
  final PeripheralManager peripheralManager = PeripheralManager();
  final CentralManager centralManager = CentralManager();

  // Bluetooth subscriptions
  StreamSubscription<DiscoveredEventArgs>? discoverySubscription;

  StreamSubscription<GATTCharacteristicWriteRequestedEventArgs>?
  handshakeSubscription;

  // Smart-ER Bluetooth identifiers
  final UUID smartERServiceUUID = UUID.fromString(
    '7b7a0001-4d53-4d41-5254-455200000001',
  );

  final UUID smartERHandshakeUUID = UUID.fromString(
    '7b7a0001-4d53-4d41-5254-455200000002',
  );

  // Handshake state
  // The rider completes one pickup; the driver tracks each scheduled rider.
  bool handshakeComplete = false;
  final Set<String> _confirmedRiders = <String>{};
  int consecutiveCloseReadings = 0;
  bool handshakeInProgress = false;
  bool _stopping = false;

  // Temporary debug-only fault injection. One attempt per app process, on
  // Android rider R-002 only. Normal builds never enter this branch.
  static const bool _debugInjectGatt133 = bool.fromEnvironment(
    'DEMO_INJECT_GATT_133',
    defaultValue: false,
  );
  static bool _debugGatt133Injected = false;

  Future<void>? _startupFuture;
  Future<void>? _handshakeFuture;

  // Wait for the Bluetooth manager to finish initializing.
  Future<bool> waitForBluetoothPoweredOn(
    BluetoothLowEnergyManager manager,
  ) async {
    if (manager.state == BluetoothLowEnergyState.poweredOn) {
      return true;
    }

    try {
      // A fresh installation can transition from unknown to unauthorized
      // after the first state check. Prompt once rather than silently timing out.
      if (manager.state != BluetoothLowEnergyState.unauthorized &&
          manager.state != BluetoothLowEnergyState.poweredOn) {
        await manager.stateChanged.firstWhere((event) =>
          event.state == BluetoothLowEnergyState.poweredOn ||
          event.state == BluetoothLowEnergyState.unauthorized,
        ).timeout(const Duration(seconds: 5));
      }
      if (manager.state == BluetoothLowEnergyState.unauthorized) {
        final authorized = await manager.authorize();
        if (!authorized) return false;
      }
      if (manager.state == BluetoothLowEnergyState.poweredOn) return true;
      await manager.stateChanged.firstWhere((event) =>
        event.state == BluetoothLowEnergyState.poweredOn,
      ).timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    }
  }

  // This confirms the local BLE exchange, not the entire pickup. The relay
  // advances only after the driver and matching rider have reported it.
  void confirmHandshake(String riderToken) {
    if (_stopping || _controller.isClosed) {
      return;
    }

    if (role == 'Driver') {
      if (!_confirmedRiders.add(riderToken)) {
        debugPrint('Duplicate pickup ignored: $riderToken');
        return;
      }
    } else {
      if (handshakeComplete) return;
      handshakeComplete = true;
    }

    _controller.add(ProximityEvent(
      ProximityStatus.connected,
      riderToken: riderToken,
    ));

    debugPrint('BLE handshake confirmed: $riderToken');
  }

  Future<void> stopDriverAdvertising() async {
    debugPrint('Stopping Driver BLE advertising...');

    try {
      await peripheralManager.stopAdvertising();

      debugPrint('Driver BLE advertising stopped.');
    } catch (error) {
      debugPrint('BLE advertising shutdown error: $error');
    }
  }

  // Driver acts as the BLE peripheral. The advertised GATT service carries
  // the current trip/rider exchange; driver acceptance is limited to eligibility.
  Future<void> startDriverAdvertising() async {
    debugPrint('startDriverAdvertising() called');

    try {
      debugPrint('Driver BLE initial state: ${peripheralManager.state}');

      if (peripheralManager.state == BluetoothLowEnergyState.unauthorized) {
        final authorized = await peripheralManager.authorize();

        debugPrint('Driver BLE authorized: $authorized');

        if (!authorized) {
          debugPrint('BLE permission was not granted.');
          return;
        }
      }

      final ready = await waitForBluetoothPoweredOn(peripheralManager);

      if (!ready) {
        debugPrint(
          'Driver Bluetooth did not become ready. '
          'State: ${peripheralManager.state}',
        );
        return;
      }

      final handshakeCharacteristic = GATTCharacteristic.mutable(
        uuid: smartERHandshakeUUID,
        properties: [GATTCharacteristicProperty.write],
        permissions: [GATTCharacteristicPermission.write],
        descriptors: [],
      );

      final smartERService = GATTService(
        uuid: smartERServiceUUID,
        isPrimary: true,
        includedServices: [],
        characteristics: [handshakeCharacteristic],
      );

      await peripheralManager.removeAllServices();
      await peripheralManager.addService(smartERService);

      debugPrint('Smart-ER GATT service registered.');

      handshakeSubscription = peripheralManager.characteristicWriteRequested
          .listen((event) async {
            try {
              if (event.characteristic.uuid != smartERHandshakeUUID) {
                await peripheralManager.respondWriteRequestWithError(
                  event.request,
                  error: GATTError.writeNotPermitted,
                );
                return;
              }

              // Match the current temporary demo trip and scheduled rider.
              // The 19-byte ASCII payload fits the default BLE write size.
              final payload = String.fromCharCodes(event.request.value);
              String? riderToken;
              for (final token in DemoRideRoster.riderNames.keys) {
                if (payload == _payloadFor(token)) {
                  riderToken = token;
                  break;
                }
              }

              if (_stopping || riderToken == null || event.request.offset != 0 ||
                  eligibleRider() != riderToken) {
                await peripheralManager.respondWriteRequestWithError(
                  event.request,
                  error: GATTError.invalidPDU,
                );
                return;
              }

              debugPrint('Rider handshake request received: $riderToken');

              // Always acknowledge a valid retry, even if already recorded.
              await peripheralManager.respondWriteRequest(event.request);

              debugPrint('Handshake acknowledgement sent: $riderToken');

              confirmHandshake(riderToken);
            } catch (error) {
              debugPrint('Handshake request error: $error');
            }
          });

      final advertisement = Advertisement(serviceUUIDs: [smartERServiceUUID]);

      await peripheralManager.startAdvertising(advertisement);

      debugPrint('Smart-ER Driver BLE advertising started.');
    } catch (error) {
      debugPrint('BLE advertising error: $error');
    }
  }

  // Rider acts as the central. Recheck eligibility before GATT operations;
  // bounded timeouts and cleanup prevent a failed attempt from blocking pickup.
  Future<void> sendHandshakeRequest(Peripheral peripheral) async {
    if (_stopping || handshakeComplete || handshakeInProgress ||
        eligibleRider() != DemoRideRoster.localRiderToken) {
      return;
    }

    handshakeInProgress = true;
    bool connectionAttempted = false;
    bool injectedGatt133 = false;

    try {
      debugPrint('Connecting to Driver...');

      connectionAttempted = true;

      if (kDebugMode &&
          _debugInjectGatt133 &&
          !_debugGatt133Injected &&
          role == 'Rider' &&
          defaultTargetPlatform == TargetPlatform.android &&
          DemoRideRoster.localRiderToken == 'R-002') {
        _debugGatt133Injected = true;
        injectedGatt133 = true;
        debugPrint('[DEBUG FAULT INJECTION] Simulating GATT error 133 once.');
        // Simulate the native plugin's failed-connect exception before
        // opening a real connection. The ordinary catch/finally handles it.
        throw PlatformException(
          code: 'IllegalStateException',
          message: 'Connect failed with status: 133 (simulated)',
        );
      }

      await centralManager
          .connect(peripheral)
          .timeout(const Duration(seconds: 10));

      debugPrint('Connected to Driver.');

      final services = await centralManager
          .discoverGATT(peripheral)
          .timeout(const Duration(seconds: 5));

      final service = services.firstWhere(
        (service) => service.uuid == smartERServiceUUID,
      );

      final characteristic = service.characteristics.firstWhere(
        (characteristic) => characteristic.uuid == smartERHandshakeUUID,
      );

      if (_stopping || eligibleRider() != DemoRideRoster.localRiderToken) return;
      debugPrint('Sending handshake request...');

      await centralManager
          .writeCharacteristic(
            peripheral,
            characteristic,
            value: Uint8List.fromList(
              _payloadFor(DemoRideRoster.localRiderToken).codeUnits,
            ),
            type: GATTCharacteristicWriteType.withResponse,
          )
          .timeout(const Duration(seconds: 5));

      debugPrint('Driver handshake acknowledgement received.');

      confirmHandshake(DemoRideRoster.localRiderToken);

      await stopRiderScanning();
    } on TimeoutException catch (error) {
      debugPrint('Handshake timed out: $error');
    } catch (error) {
      debugPrint('Handshake transmission error: $error');
    } finally {
      bool cleanupSuccessful = true;

      if (connectionAttempted) {
        try {
          if (injectedGatt133) {
            // No real GATT connection was opened. Reproduce the plugin's
            // already-removed-session error without touching native state.
            debugPrint('[DEBUG FAULT INJECTION] Simulating closed-session cleanup.');
            throw PlatformException(
              code: 'IllegalArgumentException',
              message: 'No tracked GATT session (simulated)',
            );
          }
          await centralManager
              .disconnect(peripheral)
              .timeout(const Duration(seconds: 5));

          debugPrint('Disconnected from Driver.');
        } on PlatformException catch (error) {
          // Android's BLE plugin closes and removes the GATT session on a
          // disconnected callback (including failed connections such as 133).
          // Its disconnect method throws IllegalArgumentException when no
          // tracked session exists. That means there is nothing left to clean up.
          if (error.code == 'IllegalArgumentException' &&
              defaultTargetPlatform == TargetPlatform.android) {
            debugPrint('BLE session already closed by Android. Cleanup complete.');
          } else {
            cleanupSuccessful = false;
            debugPrint('Disconnection error: $error');
          }
        } catch (error) {
          cleanupSuccessful = false;
          debugPrint('Disconnection error: $error');
        }
      }

      if (!cleanupSuccessful && !handshakeComplete) {
        // Do not open another GATT connection if teardown is uncertain.
        debugPrint('BLE cleanup could not be verified. Restart Rider Mode.');
        await stopRiderScanning();
      }

      if (cleanupSuccessful && !handshakeComplete && !_stopping &&
          eligibleRider() == DemoRideRoster.localRiderToken) {
        // Discovery is still running. Keep the attempt lock held until the
        // cooldown ends, then require three new close-range readings.
        debugPrint('Handshake failed. Retrying in 2 seconds...');
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!_stopping && eligibleRider() == DemoRideRoster.localRiderToken) {
          debugPrint('BLE recovery ready. Waiting for fresh proximity readings.');
        }
      }

      consecutiveCloseReadings = 0;
      handshakeInProgress = false;
    }
  }

  Future<void> stopRiderScanning() async {
    if (discoverySubscription == null) {
      return;
    }

    final subscription = discoverySubscription;
    discoverySubscription = null;

    try {
      await subscription?.cancel();
      await centralManager.stopDiscovery();

      debugPrint('Smart-ER Rider BLE scanning stopped.');
    } catch (error) {
      debugPrint('BLE scanning shutdown error: $error');
    }
  }

  // Proximity readings filter candidates before connection. RSSI is a noisy
  // signal-strength estimate, not proof of physical identity or precise distance.
  Future<void> startRiderScanning() async {
    debugPrint('startRiderScanning() called');
    if (!DemoRideRoster.riderNames.containsKey(DemoRideRoster.localRiderToken)) {
      debugPrint('Invalid DEMO_RIDER_TOKEN. Rebuild with a scheduled token.');
      return;
    }

    try {
      debugPrint('Rider BLE initial state: ${centralManager.state}');

      if (centralManager.state == BluetoothLowEnergyState.unauthorized) {
        final authorized = await centralManager.authorize();

        debugPrint('Rider BLE authorized: $authorized');

        if (!authorized) {
          debugPrint('Rider BLE permission was not granted.');
          return;
        }
      }

      final ready = await waitForBluetoothPoweredOn(centralManager);

      debugPrint('Rider BLE state after wait: ${centralManager.state}');

      if (!ready) {
        debugPrint(
          'Rider Bluetooth did not become ready. '
          'State: ${centralManager.state}',
        );
        return;
      }

      discoverySubscription = centralManager.discovered.listen((event) {
        if (_stopping || handshakeComplete || handshakeInProgress ||
            eligibleRider() != DemoRideRoster.localRiderToken) {
          consecutiveCloseReadings = 0;
          return;
        }
        debugPrint('Smart-ER BLE device detected!');
        debugPrint('Name: ${event.advertisement.name}');
        debugPrint('RSSI: ${event.rssi}');
        debugPrint('Services: ${event.advertisement.serviceUUIDs}');
        if (event.rssi >= -58) {
          consecutiveCloseReadings++;
        } else {
          consecutiveCloseReadings = 0;
        }

        debugPrint('Consecutive close readings: $consecutiveCloseReadings');

        if (consecutiveCloseReadings >= 3 &&
            !handshakeComplete &&
            !handshakeInProgress &&
            !_stopping) {
          _handshakeFuture = sendHandshakeRequest(event.peripheral);
        }
      });

      await centralManager.startDiscovery(serviceUUIDs: [smartERServiceUUID]);

      debugPrint('Smart-ER Rider BLE scanning started.');
    } catch (error) {
      debugPrint('Rider BLE scanning error: $error');
    }
  }

  final _controller = StreamController<ProximityEvent>.broadcast();

  @override
  Stream<ProximityEvent> get events => _controller.stream;

  @override
  Future<void> start() async {
    if (_stopping || _startupFuture != null) {
      return;
    }

    _controller.add(const ProximityEvent(ProximityStatus.searching));

    if (role == 'Driver') {
      _startupFuture = startDriverAdvertising();
    } else if (role == 'Rider') {
      _startupFuture = startRiderScanning();
    }

    await _startupFuture;
  }

  @override
  // Cancel subscriptions and stop native BLE activity before closing events.
  // This prevents callbacks from a disposed ride screen affecting a later trip.
  Future<void> stop() async {
    if (_stopping) {
      return;
    }

    _stopping = true;

    await _startupFuture;

    if (role == 'Rider') {
      await stopRiderScanning();
      await _handshakeFuture;
    }

    if (role == 'Driver') {
      await handshakeSubscription?.cancel();
      handshakeSubscription = null;

      await stopDriverAdvertising();
    }

    await _controller.close();
  }
}
