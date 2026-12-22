# OpenCode Pi

An iPhone and iPad app for your own OpenCode server. It shows the page your server
serves, so every model, menu and plugin you have there is in the app too, and new ones
appear without an app update.

- Type the server's address once; the login is kept in the iPhone's Keychain.
- Optional second address for when you're away from home. The app switches by itself.
- Copy, paste, downloads, photos and links work like in any other app.
- iOS 17 or newer, including iOS 27 on the iPhone 11.

Not made by or connected to the OpenCode team.

## Install

Every push builds `OpenCodePi.ipa` (Actions → Build → Artifacts). It is not signed;
install it with a tool that signs it with your own Apple ID, such as Sideloadly.
A free Apple ID needs the app renewed every 7 days.

## Away from home

Don't open the server's port to the internet: whoever gets in can run commands on it.
Use a private network such as Tailscale and enter the server's Tailscale address.

## Build it yourself

`brew install xcodegen && xcodegen && open OpenCodePi.xcodeproj`
