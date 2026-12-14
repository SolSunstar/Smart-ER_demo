# Smart-ER developer guide

Smart-ER is an Android proof of concept for a Smart Commute carpool and Emergency Ride Home (ERH) workflow. The driver and two riders are fictional demonstration participants. The BLE exchange and local HTTP submissions are real; journey time, route movement, ERH fares, and emergency transportation dispatch are simulated. There is no live Uber booking, payment or reimbursement service integration.

## Source map

| Location | Responsibility |
| --- | --- |
| `lib/main.dart`, `lib/screens/trip_search_screen.dart` | App entry point, main menu and role-specific scheduled rides. |
| `lib/screens/ride_screen.dart` | Poll relay, apply snapshots, manage BLE lifecycle, submit evidence, show ride progress, cancellation and completion. |
| `lib/services/ble_handshake_service.dart` | Driver peripheral advertising, rider central scanning, GATT exchange, proximity filter and failure recovery. |
| `lib/widgets/handshake_confirmation_overlay.dart` | Three-second visual confirmation of a newly accepted two-sided pickup. Does not authorize a pickup itself. |
| `lib/handshake_server.dart` | Submission transport, independent reporting per participant, completion and cancellation claims. |
| `relay/server.py` | Authoritative trip state, simulated timing, participant confirmation, pickup and drop-off, cancellation, recovery and ERH endpoints. |
| `relay/demo_submissions.py` | Bounded in-memory submission log, field validation and duplicate protection. |
| `lib/screens/emergency_ride_screen.dart`, `erh_destination_screen.dart`, `erh_tracking_screen.dart` | Reason and destination selection, combined eligibility display, simulated booking and tracking. |
| `relay/erh_policy.py`, `erh_destinations.py`, `erh_home_tokens.py`, `erh_dispatch.py` | Proposed eligibility rules, destination catalogue, Home Token validation, fictional fare quotes and booking state. |
| `lib/services/home_token.dart`, Android `HomeTokenStore.kt`, `demo/provision_home_tokens.py` | Native encrypted token storage, simulated staff issuance/revocation and Flutter bridge. |
| `lib/services/commute_notifications.dart`, Android `MainActivity.kt` and `CommuteNotificationService.kt` | Opt-in background arrival and cancellation notifications. |
| `lib/data/demo_journey.dart`, `lib/widgets/journey_map.dart`, `route_map.dart` | Fixed demonstration route, participant-specific map view and saved basemap. |
| `lib/data/ride_completion.dart`, `commute_impact.dart` | Per-passenger completed ride records and estimated impact calculations. |
| `demo/demo.ps1`, `relay/connect_phones.ps1` | Relay startup, per-device deployment, optional USB fallback and source checkpoints. |
| `test/`, `relay/test_*.py`, `demo/test_import_offline_map.py` | Flutter, relay and map import regression tests. |

## Important state transitions

1. Each installed APK has its own demo role and rider token, configured through `--dart-define` at build time. The relay is the source of truth for trip tokens, revisions, time, and participant eligibility.
2. Riders record participation before departure or cancellation context is revealed. A driver may cancel immediately; pending rider responses remain independent. An archived recovery trip can remain accessible after the driver's session resets.
3. At an eligible pickup, the driver advertises and the rider scans. The BLE service validates the matching trip/rider exchange. Local confirmation is reported to the relay by each side independently. The relay changes that passenger to onboard only after both reports; the UI overlay follows this transition.
4. The relay advances to each required stop. Completed passenger notices and submissions are deduplicated. Final impact totals sum completed passenger estimates, not actual whole-vehicle emissions or personal driver savings.
5. ERH uses reason and destination verification together. Level 1 is preliminary authorization, Level 2 refers to self-pay and the existing reimbursement review, Level 3 is ineligible. A Home Token verifies a registered destination, not the emergency. A station match does not verify train availability. Booking requires an eligible combined decision and fare within the demo cap. Repeated booking requests return the existing booking.
6. A reset of the submission dashboard clears only the log; it does not reset the commute. Trip reset and recovery retention are controlled by the relay.

## Development and demonstration

From the project root in PowerShell:

```powershell
flutter pub get
flutter analyze
flutter test
py -m unittest discover -s relay -v
py -m unittest discover -s demo -p test_import_offline_map.py -v
```

Run the relay in Terminal 1:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\demo\demo.ps1 -Action Relay
```

The app, Android notification monitor, deployment script and relay use the same version marker: `phase7-demo-v1`. A protocol change requires all three phones to be rebuilt. Do not mix previous APKs with the updated relay.

Terminal 2: after checking `demo/config.json` against the active host IPv4 address and device roster, deploy all connected phones with `.\demo\demo.ps1 -Action Deploy` or one connected phone with `.\demo\demo.ps1 -Action Deploy -DeviceSerial <configured-serial>`. The relay URL is compiled into the APK; changing computers or network addresses requires redeployment. Use local submission mode and the imported saved map by default for offline demonstrations. The dashboard is `http://127.0.0.1:8765/demo/dashboard` on the relay computer; `/health` is the connectivity check.

Keep `demo/config.json`, the imported map image and its geographic bounds together with the appropriate computer's local setup. The developer guide does not replace project-specific configuration. Keep the private signing key and token registry outside the source tree.

## Limits and future development

- Debug-only BLE and unauthenticated private LAN HTTP are prototype mechanisms, not a secure production identity or payment system. Do not expose the relay to the public internet.
- Replace the fixed roster with authenticated, expiring trip credentials. Validate the radio exchange against authorized participants and obtain actual journey data through approved integrations.
- The Home Token workflow uses fictional labels, encrypted device storage and a revocable hash registry. A production implementation needs secure issuance, staff identity/authorization and encrypted communication, with an approved address verification and retention policy.
- Review ERH policy assumptions with Smart Commute/PointA before enabling automated funding. The existing reimbursement process is not duplicated here. A real ride-provider integration needs approval, authentication, live quotes, consent, and operational safeguards; the prototype does not call that API.
- The saved map is a fixed image. Keep OpenStreetMap attribution and ensure any replacement imagery is licensed for offline use. The import tool validates the map bounds. Avoid changing the image independently of its configuration.
- Add regression tests when changing route order, eligibility policy, notification timing or cancellation behavior. Keep simulated and real functionality clearly distinguished.
