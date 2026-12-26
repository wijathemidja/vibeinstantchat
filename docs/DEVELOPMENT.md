# Development

Needs Flutter 3.50+, Go 1.26+ and a C compiler. Android also needs the SDK and NDK.

## Tests

```sh
(cd packages/vibeinstantchat_crypto && dart test)
(cd packages/vibeinstantchat_core && dart test)   # also builds and uses the real relay
(cd app && flutter test)
(cd relay && go test -race ./...)
```

## Running

```sh
(cd relay && go run . -addr 127.0.0.1:8787)
(cd app && flutter run --dart-define=VIBEINSTANTCHAT_RELAY=ws://10.0.2.2:8787/v1)   # Android emulator
```

Unencrypted `ws://` works only for this device and private IPv4 addresses. The practice chat (Settings, Tutorial) runs the full protocol inside one phone, which is how to test with a single iPhone and what App Review can use.

### A Linux PC as the second phone

```sh
cd tools/pc_peer && dart pub get
dart run pc_peer pair          # tap Show on the phone, then compare codes
dart run pc_peer chat --lan    # runs a relay too, and prints the address to enter
```

The phone and PC must be on the same Wi-Fi, and the PC's firewall must allow TCP port 8787. The test chat's key is saved unencrypted in `~/.local/share/vibeinstantchat-pc-peer/`; `dart run pc_peer forget` deletes them.

To test Ultra Secure, install Tor (`sudo pacman -S tor`) and run `dart run pc_peer chat --onion`. It runs a relay with an onion address and prints the link for the phone. This works from any network and needs no open ports.

The app's Tor library is compiled from Rust, so building the app needs `rustup` with a stable toolchain. `flutter test` does not.

Icons are drawn by `branding/build.py`. Keep it in step with the logo in `app/lib/theme.dart`.

## iPhone builds from Linux

`.github/workflows/ci.yml` compiles iOS on every push without signing. `testflight.yml` uploads when started by hand: one job builds without any keys, a second one signs and never runs outside code. To set it up:

1. Join the Apple Developer Program.
2. In App Store Connect, create an app with the bundle id `com.wijathemidja.vibeinstantchat`.
3. Under Users and Access → Integrations, create a team API key with the Admin role. Cloud signing needs it.
4. Push this repository to GitHub and add these Actions **secrets**: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the file's contents) and `ASC_TEAM_ID`.
5. Add the Actions **variable** `VIBEINSTANTCHAT_RELAY`, for example `wss://relay.example.com/s1#<key>`.
6. Run the TestFlight workflow, then install through the TestFlight app.

Never commit keys. `.gitignore` covers the usual file types.

## Purchases

All products are one-off. In App Store Connect:

1. Under Business, accept the Paid Apps agreement and fill in bank and tax details. Nothing can be bought before that.
2. In the app, under In-App Purchases, create these **non-consumable** products, all starting with `com.wijathemidja.vibeinstantchat.`: `looks`, `plus`, `plus200`, `plus300`, `plus100to200`, `plus100to300` and `plus200to300`. The last three are for people who already have some of Plus, and cost the difference. Add a name, a price and a screenshot of the instantchat Plus page.
3. TestFlight purchases are free and do not touch a real card.

On iPhones, a purchase in minute, instantchat or minutex unlocks the same thing in the others. The app leaves Apple's signed purchase in a Keychain group that only apps of one developer team can share, and the others check the signature (`SharedPurchases` in `Store.swift`). A refund reaches them once the app it was bought in has been opened again. Android has no such sharing.

For Google Play, create the same one-time products, then copy the public key from Monetisation setup into `~/.gradle/gradle.properties` as `playPublicKey=...`. Without it, the Android app treats nothing as bought.

## Age check

The app id needs the **Declared Age Range** capability, under Certificates, Identifiers & Profiles. Without it, signing or the last step of the TestFlight workflow fails.

## Tests on a device

`integration_test/phone_test.dart` covers the camera, playback from memory, secure storage and icons:

```sh
cd app && flutter test integration_test/phone_test.dart -d DEVICE
```

The `iPhone test` workflow runs it on a simulator, which has no camera.

## Code libraries in the iPhone app

`Integrity.swift` lists the frameworks instantchat ships with and treats any other as injected. The TestFlight build also stores a fingerprint of each one's machine code in the app before signing, and instantchat compares it with the code in memory while running. Builds made another way have no fingerprints and skip that comparison. A build fails if the list is out of date. Everything that can be is linked statically; Flutter, the app's own code, Tor and the crypto library have to be loaded by name.

## Export rules

`ITSAppUsesNonExemptEncryption` is `false` in `Info.plist`, so App Store Connect does not ask about encryption for each build. That fits an app that uses only standard, published algorithms and is **not distributed in France**. Whoever publishes it has to decide this for themselves.

- Keep France unticked under Pricing and Availability in App Store Connect. Offering instantchat there first needs a declaration to ANSSI, the French cybersecurity agency.
- Review the answer if instantchat ever uses an unpublished algorithm.
- US rules may still expect a yearly self-classification report by email. That is separate from Apple's question. Check before public launch.

## Check on a real iPhone

Photos, videos and the "This Phone Is Not Safe" page: the simulator can check neither the camera nor the jailbreak checks.

- [ ] Screenshot: blank image, or the other person is told
- [ ] Screen recording and AirPlay: covered
- [ ] App switcher: no content visible
- [ ] Bluetooth pairing, with `BlePairing.minRssi` tuned (needs a second phone)
