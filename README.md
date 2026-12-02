# LabPrivacy

Strips Windows 11 telemetry, ads and bloat **without slowing anything down**, and puts it back automatically when Windows Update undoes it. Plain PowerShell you can read: no downloads, no closed tools. One command undoes everything.

## What it does
- **Turns off** Microsoft telemetry, crash reports to Microsoft, typing/inking collection, activity history, the advertising ID, Find My Device, and about 20 Microsoft data-collection tasks.
- **Removes ads**: Start menu "recommendations", lock screen tips, "Let's finish setting up" nags, File Explorer OneDrive ads, apps that install themselves.
- **Turns off** Copilot, Recall, AI in Paint/Notepad, Bing in Start search, Widgets, Edge tracking/background running, Game DVR background recording.
- **Removes junk apps**: Bing News/Weather, Copilot, Cortana, Get Help, Tips, Office hub, OneNote, new Outlook, Mail, Solitaire, People, Power Automate, To Do, Feedback Hub, Maps, Films & TV, Phone Link, Skype, Teams, Clipchamp, Quick Assist, Dev Home, Widgets.
- **Stops OneDrive** only if your Desktop/Documents are not stored in OneDrive (it checks first, so no files disappear).
- **Windows Update stays on** for security fixes. It just stops surprise reboots while you're signed in, stops replacing your graphics driver, and waits 180 days before the big yearly update.
- **Defender stays on**. It only stops sending your files to Microsoft.

**Never touched:** Windows Update security patches, Defender protection, firewall, network drives, Microsoft Store, winget, Xbox app and sign-in, Photos, Calculator, Notepad, Terminal, Paint, Snipping Tool, Media Player, Windows Search, graphics drivers, power plan, Game Mode.

## Install (about 5 minutes)
1. On this page, click the green **Code** button, then **Download ZIP**. It saves to **Downloads**.
2. Open **File Explorer** (folder icon on the taskbar), click **Downloads** on the left.
3. Right-click **lab-privacy-main.zip**, click **Extract All...**, then click **Extract**. Close the window that opens.
4. Click **Start**, type `powershell`. On the right, under **Windows PowerShell**, click **Run as administrator**, then **Yes**.
   You'll see a blue or black window with `PS C:\Windows\system32>`.
5. **Look first** (changes nothing). Copy this, right-click in the window to paste it, press **Enter**:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\Downloads\lab-privacy-main\lab-privacy-main\LabPrivacy.ps1" -Check
```

6. **Apply it.** Paste this, press **Enter**. It takes 1 to 3 minutes and ends with `ALL OK - LabPrivacy installed.`

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\Downloads\lab-privacy-main\lab-privacy-main\LabPrivacy.ps1" -Install
```

7. Restart the PC (**Start**, **Power**, **Restart**).

Yellow `WARN` lines are normal (usually "cannot find the path": an app was already removed and Windows had no spare copy to delete).

If step 5 says the file doesn't exist, the folder unzipped one level up. Use this instead:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File (Get-ChildItem "$HOME\Downloads" -Recurse -Filter LabPrivacy.ps1 | Select-Object -First 1).FullName -Install
```

## When Windows fights back
A task named **LabPrivacy** runs quietly at every start-up, every sign-in, daily at 4 AM and 10 minutes after each Windows Update. Anything Windows switched back on gets switched off again and written down. To see the list (admin PowerShell):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\LabPrivacy\LabPrivacy.ps1" -ShowLog
```

## Undo everything
Admin PowerShell. Puts every setting, service and task back exactly how it was and removes the LabPrivacy task. Restart afterwards.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\LabPrivacy\LabPrivacy.ps1" -Undo
```

Removed apps don't come back by themselves: get any you miss from the **Microsoft Store** (search the name, click **Get**). A System Restore point "Before LabPrivacy" is also made when System Restore is on.

## Keep something
Before step 6, open the unzipped folder, right-click **settings.json**, **Open with**, **Notepad**. Change `true` to `false` for anything you want left alone, or delete an app's line from `removeApps` (for example keep `"Microsoft.YourPhone"` out of the list if you use **Phone Link** with your phone, or `"Microsoft.OutlookForWindows"` if you use the new **Outlook** app). **File**, **Save**, then run step 6.

## Tradeoffs
- **Windows voice typing (Win+H)** stops, because it uses Microsoft's online speech.
- **Apps can't see your location** (`locationForApps`). Set it to `false` if you use a weather or maps app that needs it.
- **Edge** will say "managed by your organization". That's just these privacy settings.
- Windows Home/Pro can't turn diagnostics below "required", so this also turns off the service that sends them.
- Not done on purpose: blocking Microsoft servers in the hosts file or firewall. That breaks Windows Update and the Store, and Defender flags it as tampering.
