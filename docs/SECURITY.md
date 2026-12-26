# Security

What instantchat protects, and what it cannot. Keep this honest: marketing must not claim more than this page.

## Protected

- **Message content** from the relay, network operators and later theft of either phone.
- **Future quantum computers**, through ML-KEM-1024 and 256-bit symmetric keys.
- **Impersonation**, because contacts share a secret exchanged in person.
- **Someone holding your locked phone**: saved chats open only with the PIN, which the phone's own hardware helps protect. Messages can be set to disappear.

## Not protected

| Risk | Detail |
|---|---|
| Another camera filming | Anyone can photograph the phone with another one. minute, which this came from, has a mode that defeats photos; this app does not |
| iOS screenshots | Apple offers no way to forbid them. We draw inside a secure text field, which is undocumented and reported broken on some iOS versions. The fallback is telling the other person, and covering the screen during recordings. **Must be tested on each iOS release** |
| Rooted or jailbroken phones | instantchat looks for jailbreaks, root, injected or altered libraries and debuggers when it starts, when you return to it and every 30 seconds, and refuses to run if it finds any. Injected code can also run before instantchat does and switch the checks off. Kernel exploits such as DarkSword leave no jailbreak files and can read memory from outside. Whoever fully controls the phone can hide from these checks, and can then read everything. Proof from Apple or Google would need a server that learns about each phone |
| Photos and videos | Both phones keep them, encrypted, until they are deleted or disappear, so the other person can look again, or film them. While recording, the camera's file exists on the phone for a moment before it is deleted |
| Nudity check | It looks for nudity and sexual content of anyone, because no tool on a phone can reliably tell child abuse material apart. It misses some and blocks some harmless pictures: in a small test it blocked 2 of 344 everyday photos, up to 12 of them when made dim, blurry or close-up, and 5 of 7 painted nudes. It was not tested on real explicit photos. A very short moment in a video can slip through. Two people can switch it off between them, by both saying they are adults or by altering the app. Apple can confirm the age of the person on newer iPhones, elsewhere it is their word, and nothing shows the age of who is in the picture, so abuse images could be shared that way. It does not read text |
| Purchases | Apple or Google know that an account bought something in instantchat. instantchat does not |
| IP addresses | With a front door, the relay does not see them and the front door does not see mailboxes. **Whoever runs both, or watches the traffic of both, can still match them by timing.** Without a front door the relay's host sees both. Nothing is logged in either case. Ultra Secure hides the address from everyone running instantchat |
| Tor | Your network and the Tor entry point can see that you use Tor, which may itself draw attention or be blocked. Someone watching both ends of a connection can match timing. Tor's own encryption is not post-quantum: a future quantum computer could reveal from recordings who connected to the relay, but not mailboxes or messages, which the sealed layer covers |
| Who talks to whom | An observer of the relay's memory could correlate two connections. Rotating ids do not hide links within one connection |
| Flooding a relay | Memory is capped, but without accounts anyone who knows the relay can fill what it has for waiting messages, and others then see "The relay is full". Someone opening very many connections can still push other phones off the notification list until they next open instantchat |
| A hostile relay | It can refuse service, and could send huge messages to use up the phone's memory and crash the app. It cannot read, change or invent messages |
| Saved chats | Whoever has the unlocked phone, or the PIN, can read everything that was not deleted. A short PIN is weaker than a password. Deleted files may linger in flash storage, still encrypted. Deleting on one phone does not delete on the other, and an altered app can ignore disappearing messages |
| Messages waiting on a relay | The relay holds them in memory until they are collected. It cannot read them, but whoever runs it can see that something waits in a mailbox, how much, and when it is collected. A hostile relay could keep copies, which stay unreadable. If the relay restarts they are lost, and the sender's phone sends them again when it is next open |
| Before the first reply | Keys follow from the pair secret alone until both have written. Someone who took that secret from a phone could read messages from that time |
| Waiting limits | The phone enforces them. An altered app could leave more, up to the relay's own limits |
| Memory wiping | Native buffers are wiped. Dart strings and garbage-collected copies cannot be, reliably |
| Duress PIN | Flash storage may keep old encrypted blocks. They need the Keychain or Keystore key, which is also deleted. Someone who already copied the phone is unaffected |
| Someone who knows how instantchat works | They may suspect a duress PIN when they see an empty app |
| Push notifications (iPhone, on by default) | Apple and the relay learn that this phone was notified, and when. The text is fixed and never says who. The relay holds the phone's push token with up to 32 days of daily ids per contact, in memory only, so it can tell that messages on those ids reach the same phone. Turning notifications off removes this |
| Groups | Whoever made the group chose the first secret of each pair in it, so others trust them until they have written to each other. People in a group may not have met each other, and see how many others there are |

"Untraceable" is therefore too strong a claim for app store text. "No accounts, and only your phones have your messages" is accurate.

## Post-quantum only

Common advice is to combine ML-KEM with an elliptic curve, in case a flaw is found in the newer algorithm. Elliptic curves are not known to be broken today; quantum computers are the concern. instantchat avoids them, as minute does, and compensates by mixing in the pair secret, so breaking ML-KEM alone is not enough unless the attacker also recorded the original Bluetooth pairing.

## Before launch

- Get legal advice on the [rules](RULES.md), [terms](TERMS.md) and [privacy policy](PRIVACY.md), and on what the law expects from a messaging service in each country, including when illegal content is reported to you. A disclaimer does not replace that.
- Put your own name, address and contact in the terms and privacy policy, and publish the policy on a web page
- In App Store Connect, declare the notification code (Device ID, for app functionality, not linked, not tracking). The relay keeps it for up to 31 days, so "Data Not Collected" would be wrong.
- Add Apple's privacy manifest for the phone's uptime, which the PIN delay reads
- Give people a private address for complaints, and read it often: App Store rule 1.2 expects prompt answers
- Android release builds are signed with a test key
- Update `tor` as soon as a version after 0.2.2 appears (see the audit below)
- Independent audit of `vibeinstantchat_core` and the pairing protocol
- Certificate pinning for the official relay
- App Attest and Play Integrity, weighed against the privacy cost

## Audit, 25 December 2026

**It does not cover how instantchat now keeps, delivers and saves messages, or its groups, which were written afterwards.** Done on minute, just before this fork, by Claude, which also wrote the code. It does not replace the independent audit above. It covered the protocol, pairing, relay, media, vault, native code, build scripts and known warnings for every package. No way was found to read messages, impersonate a contact or skip the ratchet.

Fixed:

| Found | Effect |
|---|---|
| A crafted video could give a length that is not a number | A contact could crash the iPhone app of someone with nudity protection off |
| No limit on messages, finished photos and waiting uploads in a chat | A contact could fill up memory by flooding |
| Mailboxes were limited per connection only | Someone with many connections could use several gigabytes of a relay's memory. Once it holds a million, each phone gets 128 |
| A contact's app could answer with a broken key | An unhandled error on accepting. The call now just ends |
| Keys worked out for a frame that failed stayed in memory | They are wiped |
| A nearby Bluetooth device could send messages without end while pairing | Limited to four waiting |
| A video longer than the check looks at could hide something at its end (this fork only) | Refused by the check |
| Build tools were chosen by names that can be moved | Fixed to exact versions |

Left as it is:

- **Packages inside `tor` 0.2.2**, the newest version: 18 of 561 have published warnings, which only a new version can fix. They were read by title, not traced through the code. Most are about crashes, Windows, other processors or features that look unused here. The ones to watch are `rsa` and `crypto-bigint` (timing) and `libsqlite3-sys`. They matter only with Ultra Secure on, and the sealed layer protects mailboxes and messages regardless.
- The relay has no limit per internet address, because it should not remember addresses. Put one in the web server or front door's host if it is attacked.
- No published warnings for the 89 Dart packages or the relay.
