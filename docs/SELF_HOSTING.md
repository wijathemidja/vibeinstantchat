# Running your own relay

The relay is a project of its own, [instantchat-relay](https://github.com/wijathemidja/instantchat-relay), and its page explains how to run it. This repository includes it as a submodule in `relay/`, at the version the app was tested with. If that folder is empty, run `git submodule update --init`.

## In the app

Open Settings → Relay and paste the full link, `wss://your-host/s1#<key>`. Relays on the internet must use `-seal-key`; the app refuses plain ones. Only addresses on your home network may go without. The relay does not limit messages per day; only the app counts them.
