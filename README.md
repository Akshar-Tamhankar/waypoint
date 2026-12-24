# Waypoint

Sets your iPhone's location for every app, from the phone itself. Needs iOS 17.4 or later.

It uses the same developer feature Xcode uses to simulate a location. A loopback VPN lets the phone
talk to its own developer service, so no computer is involved after setup.

## Setup (once, on a Mac or Windows PC with a USB cable)

You sign the app with your own Apple ID and use your own pairing file. Never use or share someone else's.

**On a Mac**

1. Download `Waypoint.ipa` from this repo's **Releases** page.
2. Install [iloader for Mac](https://github.com/nab138/iloader/releases/latest/download/iloader-darwin-universal.dmg).
   You don't need iTunes.
3. Plug in your iPhone, unlock it and tap **Trust**. It should appear in iloader.
4. Sign in to iloader with your Apple ID, click **Import IPA** and choose `Waypoint.ipa`.
5. In iloader, open **Manage Pairing File** and click **Export**. In Finder, click your iPhone in the
   sidebar, open the **Files** tab and drag the file onto **Waypoint**. Then delete it from the Mac.
   It gives access to your phone, so treat it like a password.

**On a Windows PC**

1. Download `Waypoint.ipa` from this repo's **Releases** page.
2. Install the Apple software and [iloader](https://iloader.app). In PowerShell, run these one at a time
   and approve the Windows prompts:

   ```powershell
   winget install --id Apple.iTunes -e
   ```

   ```powershell
   winget install --id Apple.AppleMobileDeviceSupport -e
   ```

   ```powershell
   winget install --id nabdev.iloader -e
   ```

3. Plug in your iPhone, unlock it and tap **Trust**. It should appear in iloader.
4. Sign in to iloader with your Apple ID, click **Import IPA** and choose `Waypoint.ipa`.
5. In iloader, open **Manage Pairing File** and click **Export**. In iTunes, copy the file to the phone:
   phone icon > **File Sharing** > **Waypoint** > **Add File**. Then delete it from the PC.
   It gives access to your phone, so treat it like a password.

**On the iPhone**

1. Trust your certificate in **Settings > General > VPN & Device Management**.
2. Turn on **Settings > Privacy & Security > Developer Mode**. The phone restarts.
3. Open Waypoint, tap the gear and check that the pairing file says **Imported**.
4. Follow the three VPN steps on that screen. Turn off any other VPN, since iOS runs one at a time.
5. On Wi-Fi with internet, pick a place and tap **Set location**. Allow location, local network and
   notifications. The first run downloads Apple's developer files. Wait for **Active**.

Tap **Stop and use real location** when you're done. While it's on, everyone you share your location
with sees the simulated one, and so may emergency services.

## Problems

| Message | Fix |
| --- | --- |
| iloader error -29004 | In iloader's settings, click **Reset Anisette State**, then sign in again. |
| iloader error -22406 | Check your password. |
| iloader error -20209 | Apple locked the account for now. Unlock it at [iforgot.apple.com](https://iforgot.apple.com/). |
| iPhone doesn't appear in iloader (Windows) | Install Apple Mobile Device Support (Windows step 2), then reopen iloader. |
| Turn on the loopback profile | Turn on `loopback.yaml` in Clash Mi. |

Don't run commands that strangers post as fixes for these errors. Some are malware.

## What needs a connection

| Situation | What happens |
| --- | --- |
| Internet drops while active | Nothing. The link is inside the phone. |
| Wi-Fi changes or drops while active | The existing link is kept if it still works. |
| The link dies | It reconnects by itself and sends a notification. Your real location can show until it's back. |
| Switching to cellular while active | The link is kept as long as it responds, and slow replies are tolerated. |
| Starting or reconnecting on cellular only | iOS blocks it. With Clash Mi on, turn on Airplane Mode, wait for **Active**, then turn it off. Or join any Wi-Fi. |
| After restarting the phone | Start once with internet so the developer files can be installed again. |
| You swipe Waypoint away | Spoofing stops. Leave it in the background instead. |

## Limits

- With a free Apple ID, the app expires after 7 days and has to be reinstalled or refreshed.
- Changing your passcode invalidates the pairing file. Export a new one.
- Apps can detect a simulated location, and your IP address still shows roughly where you are.

Built on [idevice](https://github.com/jkcoxson/idevice). Its license is in `THIRD_PARTY_LICENSES.txt`.
