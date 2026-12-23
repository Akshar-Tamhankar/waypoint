# Waypoint

Sets your iPhone's location for every app, from the phone itself. Needs iOS 17.4 or later.

It uses the same developer feature Xcode uses to simulate a location. A loopback VPN lets the phone
talk to its own developer service, so no computer is involved after setup.

## Setup (once, needs a computer and cable)

1. Get `Waypoint.ipa` from the latest run in this repo's **Actions** tab, and unzip the download.
2. On Windows, install iTunes and [iloader](https://iloader.app). Plug in your phone and unlock it.
3. In iloader, sign in and import `Waypoint.ipa` to install it.
4. In iloader, open **Manage Pairing File** and **Export** the file. After step 3 you can
   copy it over USB in iTunes: phone icon > **File Sharing** > **Waypoint** > **Add File**.
   Treat it like a password.
5. On the phone, trust your certificate in **Settings > General > VPN & Device Management**, and turn
   on **Settings > Privacy & Security > Developer Mode**.
6. Open Waypoint, go to **Settings**, check the pairing file says Imported, and follow the three VPN steps.
7. Connect to Wi-Fi with internet, pick a place and tap **Set location**. The first run downloads
   Apple's developer files. Allow location, local network and notifications.

## What needs a connection

| Situation | What happens |
| --- | --- |
| Internet drops while active | Nothing. The link is inside the phone. |
| Wi-Fi changes or drops while active | The existing link is kept if it still works. |
| The link dies | It reconnects by itself and sends a notification. Your real location can show until it's back. |
| Starting or reconnecting on cellular only | Join any Wi-Fi, or turn on Airplane Mode until it says Active. |
| After restarting the phone | Start once with internet so the developer files can be installed again. |
| You swipe Waypoint away | Spoofing stops. Leave it in the background instead. |

## Limits

- With a free Apple ID, the app expires after 7 days and has to be reinstalled or refreshed.
- Changing your passcode invalidates the pairing file. Export a new one.
- Apps can detect a simulated location, and your IP address still shows roughly where you are.

Built on [idevice](https://github.com/jkcoxson/idevice) (MIT).
