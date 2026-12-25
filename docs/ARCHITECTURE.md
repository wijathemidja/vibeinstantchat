# Architecture

vibeinstantchat is a fork of minute. Its key labels and Bluetooth ids are different on purpose, so the two can never pair or talk: a minute user's messages must not end up in an app that keeps them longer. Only the connection to the relay is the same, so one relay can serve both.

## Main decisions

| Decision | Why |
|---|---|
| Flutter | One codebase; all UI is identical on both platforms |
| Own Go relay, not Supabase | Supabase is a database with request logs. The relay has no storage at all, and the same binary serves self-hosters |
| Bluetooth pairing, not NFC | iOS does not let ordinary apps exchange data with another phone over NFC |
| ML-KEM-1024, no elliptic curves | Requested. See the trade-off in [SECURITY.md](SECURITY.md) |
| C libraries through FFI | mlkem-native and Monocypher are established constant-time code; nothing is hand-written |

## Pairing (once, in person)

One phone advertises over Bluetooth LE and the other connects if the signal is strong enough to mean touching distance.

1. Finder sends an ML-KEM public key and a commitment to a random nonce.
2. Shower replies with a ciphertext and its own nonce.
3. Finder reveals its nonce.

Both derive a 256-bit **pair secret** and a six-digit code that people compare aloud. The commitment gives a man in the middle one blind guess in a million. A phone showing itself answers at most five attempts before the person has to start again, because each answer lets the other side see the code before committing to it.

## Rotating ids

There are no user ids. Phones listen on mailboxes computed like authenticator codes: `KDF(shared key, time period)`. Ring mailboxes change every 15 minutes and conversation mailboxes every minute. Only the paired phones can compute them. Knowing the current id is the only credential the relay needs, so there is nothing to log in to.

## Starting a conversation

| Step | Contents (encrypted under the pair secret) |
|---|---|
| Ring | conversation id, time, fresh public key |
| Accept | ciphertext to that key, second fresh public key |
| Confirm | ciphertext to the second key, proof of the derived key |

The conversation key mixes both fresh ML-KEM secrets with the pair secret. An attacker has to break both. Decline and cancel frames look the same as the rest.

Each conversation also produces the next pair secret, so a stolen one is useless after the pair's next two conversations. A phone keeps the secret of the last conversation it held as well as the new one, and a caller rings under both. If one phone fails to save the new secret, they meet on the older one, so they cannot drift apart. No clock is involved.

## Messages

A double ratchet with ML-KEM in place of Diffie-Hellman. Every message has its own key, deleted after use. Each change of speaker mixes in a new ML-KEM secret, and a 15-second heartbeat keeps this going when nobody types. Headers are encrypted. Every frame is exactly 8192 bytes, so rings, messages and heartbeats are the same size.

Messages exist only in memory. They are dropped when either person ends, after 60 seconds of silence, or when the app is backgrounded.

## Groups

A group is a star of the same one-to-one conversations. The host rings up to seven contacts, each gets their own encrypted link and ratchet, and the host's phone passes messages between them. Guests need not have met. Each person has a seat number that the host sets from the link a message arrived on, so guests cannot pose as each other. The group ends when the host leaves.

## Photos and videos

Taken with the camera inside vibeinstantchat, not chosen from the library. The phone's camera can record only into a file, so that one file is read into memory and deleted at once; photos are redrawn, which drops where and how they were taken. From then on the bytes exist only in memory.

An item is cut into pieces that fill ordinary frames, so the relay cannot tell a piece from a message, though it can see a burst of frames. At most 40 pieces travel unconfirmed, lost ones are repeated, and all uploads together stay under the relay's rate limit. Both phones can open it until the conversation ends, when it is wiped. Beyond 2000 messages or 64 MB of photos and videos, the oldest go first. Videos play from memory (`AVAssetResourceLoader` on iPhone, `MediaDataSource` on Android). Limits: 400 KB for a photo, 4 MB and ten seconds for a video. Groups share photos only.

### Nudity check

Both phones check every photo and video for nudity and sexual content: the sender's before Send can be tapped, and the receiver's before anything is shown, in case the sender runs an altered app. What fails is wiped and the person is told why. Nothing is uploaded, stored or reported. Whatever cannot be checked is refused too.

- The model is [Marqo/nsfw-image-detection-384](https://huggingface.co/Marqo/nsfw-image-detection-384) (Apache-2.0), a small vision transformer. `tools/look_model.py` turns it into `app/assets/look.bin`, whose hash the app checks.
- `packages/vibeinstantchat_crypto/src/look.c` runs it in plain C, so no machine learning library is needed and both systems get the same answer. It matches the original to within 0.002.
- Photos are checked whole and as squares along the longer side. Videos are checked at about one random moment every 0.8 seconds, and refused if longer than eleven seconds. A picture that passed is not checked again when it is reopened.
- The first time something is blocked in a conversation between two, that phone's owner can allow nudity with that one person. It is off unless both do so, starts with the next conversation, never applies in groups, and is asked once per person. What is blocked is always deleted. The other phone is never told.
- Before offering that choice, iPhones with iOS 26 or later ask Apple whether the person is 18 or over (Declared Age Range). Under 18, nudity is blocked with everyone and not offered again for half a year. Without an answer, and on Android and older iPhones, it rests on the person's own word and starts after 24 hours.
- The limit is `lookLimit` in `app/lib/look.dart`.

## Purchases

Two one-off products, bought through Apple or Google. The app checks the store's signature on the phone each time it starts and there is no purchase server, no account, and nothing about purchases in the vault. That also means a modified app could unlock them, which is accepted: see the daily limit below.

## Notifications

iPhones close vibeinstantchat's connection in the background. Each contact pair derives a **bell** id that changes daily. A phone registers its Apple push token with the next 30 days of its bells; a caller sends the bell along with the ring. The relay notifies the phone only if it is not connected, at most every 20 seconds. The ring repeats for two minutes, long enough to open the app and enter the PIN. A wiped phone unregisters with iOS, so a duress PIN is not given away by later calls.

## Sealed connections

Over the internet, the traffic between phone and relay has its own encryption inside TLS (`relay/seal.go`, `seal.dart`). The relay link carries a fingerprint of the relay's ML-KEM-1024 key. The phone sends a ciphertext to that key together with a fresh public key, and the relay answers with a ciphertext to the fresh one, so stealing the relay's key later does not open old recordings. Every message is padded to one size.

This lets a **front door** (`relay/front.go`), or Tor, carry the connection without learning mailboxes, while the relay never learns the phone's address.

## Ultra Secure

An optional setting. The app runs Tor inside itself (Arti, through the `tor` package) and connects only to the relay's onion address, with a separate route for each connection. There is no fallback to an ordinary connection. Notifications are off, because a push token identifies the phone to the relay and Apple. Tor runs only while vibeinstantchat is unlocked, and its files are deleted when the setting is turned off or the app is wiped.

## Vault

Contacts, settings and the daily count are encrypted under a random key, wrapped by the PIN through Argon2id (64 MiB, 3 passes) and stored in the Keychain or Keystore, this device only. There are always two slots, so the data does not show whether a duress PIN exists. Four wrong PINs start growing delays; ten erase the vault. Delays are measured from when the phone started, not by its date, which anyone can change; a restart begins the wait again. A password can be used instead of a PIN. Entering the duress PIN runs the slow step once, like the main PIN.

iPhones keep the Keychain when an app is deleted. A marker file, deleted with the app, tells a new install to erase what the old one left. That happens when vibeinstantchat is next opened, not when it is deleted.

## Daily limit

100 messages a day, plus 100 per upgrade, counted on the phone. A modified app could bypass it. Enforcing it on the server would need a stable identity, which is what vibeinstantchat avoids. A possible fix is blind-signed tokens: the relay can check that a message is paid for without learning who sent it.
