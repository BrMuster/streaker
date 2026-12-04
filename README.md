# 🔥 Streaker

A small Windows app that keeps your Discord game streaks going. Click **Start now** (or let it run every day at a set time) and it will:

1. Open Discord
2. Open each Steam game on your list, one at a time
3. Let each game run for the number of seconds you pick, then close it
4. Close Discord when it's done

5. Optionally, post a "streak run done" message to your Discord

Everything happens on your own PC. There are no accounts or passwords, and the only internet call Streaker makes itself is the optional Discord alert.

## What you need

- Windows 10 or 11 (it uses the PowerShell that comes with Windows, so nothing to install)
- Steam, with the games you want installed
- Discord desktop app (optional: if it's missing, Streaker skips that step)

## Get it running

1. Download this repo (green **Code** button, then **Download ZIP**) and unzip it somewhere it can stay, for example `Documents\streaker`.
2. Make a Desktop shortcut: open the unzipped folder, click the address bar, type `powershell` and press Enter. Then paste this and press Enter:

   ```powershell
   $ws = New-Object -ComObject WScript.Shell; $l = $ws.CreateShortcut("$([Environment]::GetFolderPath('Desktop'))\Streaker.lnk"); $l.TargetPath = 'powershell.exe'; $l.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PWD\Streaker.ps1`""; $l.WorkingDirectory = "$PWD"; $l.IconLocation = "$PWD\fire.ico,0"; $l.Save()
   ```

3. Double-click **Streaker** on your Desktop.

> Don't double-click `Streaker.ps1` itself: Windows will just ask which app to open a text file with. Use the shortcut.

## Using it

- **Your Steam games** (left): every installed game Streaker found. Search, then double-click a game to add it.
- **Routine** (right): runs top to bottom. Use **Up** / **Down** to reorder, double-click to remove.
- **Seconds per game**: how long each game stays open (60 = 1 minute, lowest is 5).
- **Daily schedule**: pick a time and click **Turn on daily run**. It runs while you're signed in to Windows; if the PC was asleep, it runs as soon as it wakes.
- **Start now** runs the routine right away. You can close the window while it runs. **Stop** ends it.
- **Theme** (Dark / Light) and **Text size** are remembered.
- **Discord alert when finished** (optional): Streaker posts a short summary to a Discord channel when a run ends, so you get a ping on your phone. See below.

The box at the bottom shows each step as it happens.

## Discord alert setup

Streaker uses a Discord **webhook**: a private posting link for one channel. No login, no password, and it can't read anything; it can only post into that channel.

1. In Discord, pick a channel in a server you own. To alert just yourself, make a private server with only you in it (**+** in the server list, **Create My Own**).
2. Hover the channel, click the gear (**Edit Channel**), go to **Integrations**, then **Webhooks**, then **New Webhook**, then **Copy Webhook URL**.
3. In Streaker, click **Set webhook link...**, paste the link, and click **Save**.
4. Click **Send test alert**. A message from "Streaker" should appear in the channel.

Treat the link like a key: anyone who has it can post in that channel. Streaker keeps it only in `settings.json` on your PC. If it ever leaks, delete the webhook in Discord and make a new one.

## Good to know

- Streaker tells a game is running by looking for a program inside that game's Steam folder. Games that open through their own launcher first (EA app, Rockstar, Ubisoft, etc.) may not be detected. Streaker skips those after 3 minutes and says so in the log.
- Your choices are saved in `settings.json` and the history in `streak_log.txt`, both next to `Streaker.ps1`. Neither leaves your PC.
- The daily run is a normal Windows Task Scheduler task called **Streaker daily**. **Turn off** removes it.

## For tinkerers

```powershell
.\Streaker.ps1          # open the window
.\Streaker.ps1 -Run     # run the routine with no window (what the daily task does)
.\Streaker.ps1 -Check   # list the games it can see
```

`tools/make_icon.ps1` redraws `fire.ico`.

## License

MIT, see [LICENSE](LICENSE).
