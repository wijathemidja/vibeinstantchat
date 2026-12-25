# instantchat

A messenger where you can only add people you are standing next to, and your messages are only on your phones. No accounts, no names, no cloud.

- End-to-end encrypted with post-quantum keys (ML-KEM-1024) that change as you talk
- People are added by holding two phones together, over Bluetooth
- Write at any time. If the other person is away, the message waits on the relay, encrypted and in memory only, and is forgotten once it arrives
- Chats are saved on your phone, locked with your PIN, and can disappear after a time you choose
- Groups of up to eight
- PIN or password, and a duress PIN that erases everything
- Optional Ultra Secure mode over Tor
- A small relay that you can run yourself, that keeps nothing on disk and no logs

**Not independently audited. Do not rely on it for anyone's safety yet.** Read [what is and is not protected](docs/SECURITY.md) first.

## Who made this

**Claude**, Anthropic's AI model, wrote the code, protocol design, tests, icons and documents, using Claude Code. [@wijathemidja](https://github.com/wijathemidja) had the idea, decided what it should do, tested it on real phones and prompted Claude to build it.

## Where it comes from

instantchat is a fork of minute, a messenger for being in the moment. minute has live conversations that both people join and that leave nothing behind. instantchat works like an ordinary messenger instead: you can write to someone who is away, chats are saved, photos and videos can be opened again, and there is no Shield mode against cameras. The two apps cannot talk to each other.

## Finding your way

| Folder | What it is |
|---|---|
| `app/` | Flutter app for iOS and Android |
| `packages/vibeinstantchat_core/` | Protocol, chats, vault |
| `packages/vibeinstantchat_crypto/` | Bindings to mlkem-native and Monocypher |
| `relay/` | In-memory Go relay, a single binary |
| `branding/` | Icons and the script that draws them |
| `tools/` | A Linux PC as a second test phone, and build checks |

- [Architecture and protocol](docs/ARCHITECTURE.md)
- [Security](docs/SECURITY.md)
- [Building and testing](docs/DEVELOPMENT.md)
- [Running your own relay](docs/SELF_HOSTING.md)

## Made by others

- [mlkem-native](https://github.com/pq-code-package/mlkem-native) and [Monocypher](https://monocypher.org), with their licences in `packages/vibeinstantchat_crypto/src/third_party/`
- [Marqo/nsfw-image-detection-384](https://huggingface.co/Marqo/nsfw-image-detection-384), the nudity check, under Apache-2.0 (`app/assets/look.LICENSE.txt`)
- `app/test/painting.jpg` is Goya's *La maja desnuda* (about 1800), used to test the nudity check
- Tor support through the [`tor`](https://pub.dev/packages/tor) package and Arti

## Licence

[MIT](LICENSE), except the third-party parts above, which keep their own licences.
