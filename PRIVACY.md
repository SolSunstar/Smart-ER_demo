# Privacy and local deployment configuration

Personal ADB device serial numbers and machine-specific relay IP addresses have been intentionally omitted from the current public source for privacy purposes. These identifiers are specific to the original demonstration hardware and are not required to understand or develop Smart-ER. The public repository contains a configuration template instead. Historical revisions may still contain the original values.

## Set up a local deployment

If you already have a working `demo/config.json`, keep it. Otherwise, from the project root in PowerShell:

```powershell
Copy-Item demo/config.example.json demo/config.json
adb devices
ipconfig
```

Edit `demo/config.json` to replace `YOUR_PRIVATE_IPV4` with the private IPv4 address of your relay computer and the three serial placeholders with the ADB identifiers of your own authorized phones. Keep the `Driver` and `Rider` role assignments and the fictional `R-001` and `R-002` rider tokens. See `SMART_ER_DEVELOPER_GUIDE.md` for setup, tests and deployment. Normal deployments use the private local configuration; `relay/connect_phones.ps1` also accepts explicit `-Serials` for a specific subset of phones.

Keep the actual `demo/config.json` untracked and ignored. Retain different local copies on different computers as needed. Keep Android signing keys, ADB authorization keys, Home Token registries and real service credentials outside the source tree. External webhook endpoints, if used, are supplied at runtime. Do not upload personal configuration, private checkpoints or debug APKs containing private settings. Checkpoint archives can include the local deployment configuration; review them before sharing.

Smart-ER uses fictional demo participant identifiers and a trusted private network. These are not production authentication credentials. No real residential addresses or payment credentials should be used in this prototype.
