<div align="center">

# Deskbar

**Clean dark Wallpaper Engine clock with weather, Spotify seekbar, and live PC stats.**

[![Steam Workshop](https://img.shields.io/badge/Steam_Workshop-Subscribe-1b2838?style=for-the-badge&logo=steam&logoColor=white)](https://steamcommunity.com/sharedfiles/filedetails/?id=3866577850)
[![Download Deskbar.zip](https://img.shields.io/badge/Download-Deskbar.zip-9a6bff?style=for-the-badge&logo=windows&logoColor=white)](https://github.com/Fluffez/deskbar/releases/latest/download/Deskbar.zip)
[![Latest Release](https://img.shields.io/github/v/release/Fluffez/deskbar?style=for-the-badge&color=27272a&labelColor=18181b)](https://github.com/Fluffez/deskbar/releases/latest)
[![License](https://img.shields.io/badge/License-MIT-27272a?style=for-the-badge&labelColor=18181b)](LICENSE)

<br>

<img src="wallpaper/preview.jpg" alt="Deskbar preview" width="820">

</div>

---

## Install

1. Subscribe on **[Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3866577850)**.
2. Click **[Download Deskbar.zip](https://github.com/Fluffez/deskbar/releases/latest/download/Deskbar.zip)** above and extract it to a folder.
3. Run as administrator  **`SETUP.cmd`**.
   - Installs the local helper (`127.0.0.1:47811`, no external telemetry).
   - Installs and configures **LibreHardwareMonitor** (`127.0.0.1:8085`) for temps, fans, and clocks *(approve the Windows prompt once)*.
   - Copies **Deskbar** into Wallpaper Engine.
4. Open **Wallpaper Engine** → **Installed** → **Deskbar** → **OK**.

> For smooth animations on desktop, set **Settings → Performance → FPS** to **60** or **144**. Keep **Other application fullscreen** set to **Pause** so games lose ~0 FPS.

## What You Get

| Feature | Details |
| :--- | :--- |
| **Clock & Date** | Customizable formats (`DD / MM / YYYY`, `MM / DD / YYYY`, `YYYY / MM / DD`, full text), optional analog dial |
| **Weather** | Automatic local detection via Windows Location (or manual city override) |
| **Spotify / Media** | Album art, clickable seekbar, play/pause/next/prev controls, adjustable bottom audio bars |
| **Live PC Stats** | CPU, RAM, GPU, drives, network graph + ping, top processes, system info |
| **Sensors** | CPU/GPU temps, clocks, power, VRAM, per-core load, fans via LibreHardwareMonitor *(auto-hides if offline)* |
| **5 Layouts** | Bento, Mirrored, Right Dock, Left Dock, Cinema |
| **Custom Media** | Use your own image, GIF, MP4, or WebM as the background |

## Uninstall

Double-click **`helper\uninstall.cmd`** to remove the helper, startup shortcut, and LibreHardwareMonitor scheduled task.

## License

MIT
