# Architecture

instantchat is a fork of minute. Its key labels and Bluetooth ids are different on purpose, so the two can never pair or talk: a minute user's messages must not end up in an app that keeps them longer. Only the connection to the relay is the same, so this relay can serve both. minute's own relay cannot serve instantchat, because it does not hold messages.

## Main decisions

| Decision | Why |
|---|---|
| Flutter | One codebase; all UI is identical on both platforms |
| Own Go relay, not Supabase | Supabase is a database with request logs. The relay keeps nothing on disk, and the same binary serves self-hosters |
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

There are no user ids. Phones listen on mailboxes computed like authenticator codes: `KDF(shared key, time period)`. Each person's mailbox changes every day, and a phone listens to the last eight days so that nothing which waited is missed. Only the paired phones can compute them. Knowing the current id is the only credential the relay needs, so there is nothing to log in to.

## Messages

There is nothing to accept: once two people have paired, either can write at any time.

A double ratchet with ML-KEM in place of Diffie-Hellman. It starts from the pair secret, so both can write first, even at the same moment with the other phone off. Every message has its own key, deleted after use, and each reply mixes in a new ML-KEM secret. Until the first reply, keys are only as secret as the pair secret. Headers are encrypted. Every frame is exactly 8192 bytes.

Before a frame is sent, the chat with its new ratchet state is saved, so a key is never used twice, even if the app is stopped.

### People who are away

`relay/wait.go` keeps frames in memory only:

1. The sender leaves a frame in the other person's mailbox. The relay answers that it has it ("Sent").
2. The other phone collects it, saves it, and only then confirms. The relay then forgets the frame, its mailbox and its key.
3. The other phone sends an encrypted receipt the same way ("Delivered"), which is forgotten in turn.

The relay hands out at most 32 unconfirmed frames at once, and repeats whatever was not confirmed when a phone returns. It gives a new random number at each start. A phone that sees a new number knows that everything waiting was lost, and sends again whatever has no receipt. Repeats are recognised by their id.

| | Free | Plus |
|---|---|---|
| Waits for at most | 1 day | 7 days |
| Messages waiting at once | 50 | 500 |
| Photos and videos waiting at once | 20 MB | 100 MB |

After that a message shows "Not delivered" and can be sent again. The phone enforces these limits, because the relay cannot know who paid. The relay has its own: 1024 frames per mailbox, and a total set with `-wait-memory`.

### Saved chats

Each chat is one file, encrypted under a random key that is kept in the vault, so only the PIN opens it. It is padded, its name says nothing, and it is replaced in one step. Photos and videos are kept as the encrypted frames they arrived in. The folder is left out of backups. The duress PIN, ten wrong PINs, Erase Everything and reinstalling destroy the key first and then the files.

### Disappearing messages

Either person can set a time, which both phones then use. Every message carries the time it was sent with. On the receiving phone it counts from when the message is read, on the sending phone from when it is delivered. Expired messages are also removed when the app opens.

## Groups

Whoever makes a group gives every two members a secret of their own, through the chats they already have. From then on each phone sends to every other directly, so nobody has to be online for the others, and nobody can pose as someone else. At most eight people. The creator knows the first secret of every pair, so could read what two others write until they have both written; replies then replace it.

## Photos and videos

Taken with the camera inside instantchat, not chosen from the library. The phone's camera can record only into a file, so that one file is read into memory and deleted at once; photos are redrawn, which drops where and how they were taken. From then on it is only ever stored encrypted.

An item is cut into pieces that fill ordinary frames, each encrypted under a random key made for that item, and left in a mailbox that follows from it. The relay cannot tell a piece from a message, though it can see a burst of frames. Text goes ahead of pieces. The message that names the item and its key is sent once all pieces have reached the relay. If the app is closed in between, it carries on where it was.

Videos play from memory (`AVAssetResourceLoader` on iPhone, `MediaDataSource` on Android). Limits: 400 KB for a photo, 4 MB and ten seconds for a video. Groups share photos only.

### Nudity check

Both phones check every photo and video for nudity and sexual content: the sender's before Send can be tapped, and the receiver's before anything is shown, in case the sender runs an altered app. What fails is wiped and the person is told why. Nothing is uploaded, stored or reported. Whatever cannot be checked is refused too.

- The model is [Marqo/nsfw-image-detection-384](https://huggingface.co/Marqo/nsfw-image-detection-384) (Apache-2.0), a small vision transformer. `tools/look_model.py` turns it into `app/assets/look.bin`, whose hash the app checks.
- `packages/vibeinstantchat_crypto/src/look.c` runs it in plain C, so no machine learning library is needed and both systems get the same answer. It matches the original to within 0.002.
- Photos are checked whole and as squares along the longer side. Videos are checked at about one random moment every 0.8 seconds, and refused if longer than eleven seconds. A picture that passed is not checked again when it is reopened.
- The first time something is blocked in a chat between two, that phone's owner can allow nudity with that one person. It is off unless both do so, starts the next time the app is unlocked, never applies in groups, and is asked once per person. What is blocked is always deleted. The other phone is never told.
- Before offering that choice, iPhones with iOS 26 or later ask Apple whether the person is 18 or over (Declared Age Range). Under 18, nudity is blocked with everyone and not offered again for half a year. Without an answer, and on Android and older iPhones, it rests on the person's own word and starts after 24 hours.
- The limit is `lookLimit` in `app/lib/look.dart`.

## Purchases

One-off products, bought through Apple or Google: the Icon & Colour Pack, and Plus with 100, 200 or 300 more messages a day. Neither shop can lower a price for someone who has part of it already, so each step up is a product of its own that costs the difference (`Purchases` in `app/lib/store.dart`). The app checks the store's signature on the phone each time it starts and there is no purchase server, no account, and nothing about purchases in the vault. That also means a modified app could unlock them, which is accepted: see the daily limit below.

## Notifications

iPhones close instantchat's connection in the background. Each contact pair derives a **bell** id that changes daily. A phone registers its Apple push token with the next 30 days of its bells; a sender sends the bell along with a message. The relay notifies the phone at once if it is not connected, and after two seconds if it seems connected but stays silent, since it may have fallen asleep without a goodbye. It does so at most every 20 seconds. A wiped phone unregisters with iOS, so a duress PIN is not given away by later messages.

## Sealed connections

Over the internet, the traffic between phone and relay has its own encryption inside TLS (`relay/seal.go`, `seal.dart`). The relay link carries a fingerprint of the relay's ML-KEM-1024 key. The phone sends a ciphertext to that key together with a fresh public key, and the relay answers with a ciphertext to the fresh one, so stealing the relay's key later does not open old recordings. Every message is padded to one size.

This lets a **front door** (`relay/front.go`), or Tor, carry the connection without learning mailboxes, while the relay never learns the phone's address.

## Ultra Secure

An optional setting. The app runs Tor inside itself (Arti, through the `tor` package) and connects only to the relay's onion address, with a separate route for each connection. There is no fallback to an ordinary connection. Notifications are off, because a push token identifies the phone to the relay and Apple. Tor runs only while instantchat is unlocked, and its files are deleted when the setting is turned off or the app is wiped.

## Vault

Contacts, settings, the key to the saved chats and the daily count are encrypted under a random key, wrapped by the PIN through Argon2id (64 MiB, 3 passes) and stored in the Keychain or Keystore, this device only. There are always two slots, so the data does not show whether a duress PIN exists. Four wrong PINs start growing delays; ten erase the vault. Delays are measured from when the phone started, not by its date, which anyone can change; a restart begins the wait again. A password can be used instead of a PIN. Entering the duress PIN runs the slow step once, like the main PIN.

iPhones keep the Keychain when an app is deleted. A marker file, deleted with the app, tells a new install to erase what the old one left. That happens when instantchat is next opened, not when it is deleted.

## Daily limit

100 messages a day, plus 100 per upgrade, counted on the phone. A modified app could bypass it. Enforcing it on the server would need a stable identity, which is what instantchat avoids. A possible fix is blind-signed tokens: the relay can check that a message is paid for without learning who sent it.
