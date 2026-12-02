# Investor's Clock — iPhone app

## Run it on your iPhone

1. Double-click `InvestorsClock.xcodeproj` to open it in Xcode.
2. In the left sidebar click the blue **InvestorsClock** project icon, then the
   **Signing & Capabilities** tab. Under **Team**, pick your Apple ID
   ("Your Name (Personal Team)"). If it isn't listed, choose **Add an Account…**.
   If Xcode says the bundle identifier is taken, change
   `com.temxyz.investorsclock` to something unique, e.g. add your initials.
3. Plug in your iPhone and unlock it. Tap **Trust** if it asks.
4. At the top of Xcode, pick your iPhone as the run destination, then press
   **Run** (▶).
5. The first time only:
   - iPhone: **Settings → Privacy & Security → Developer Mode → On**, then restart
     the phone when asked.
   - If the app won't open ("Untrusted Developer"): **Settings → General → VPN &
     Device Management** → your Apple ID → **Trust**.

With a free Apple ID the app works for 7 days; after that, plug in and press Run
again.

## How it reaches the clock

The app saves your settings to the `clock-settings` feed on your Adafruit IO
account. The clock reads it at each price update (about every minute while the
market is open, every 10 minutes otherwise; press UP on the clock to update
now) and reports back on `clock-status`.
