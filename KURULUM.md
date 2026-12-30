# Deskbar — Tek Tık Kurulum

1. `Deskbar.zip` dosyasını bir klasöre çıkar.
2. **`SETUP.cmd`** dosyasına çift tıkla.
   - Sistem servisini (`127.0.0.1:47811`) kurup başlatır.
   - **LibreHardwareMonitor** yoksa `winget` ile kurar, **Remote Web Server (port 8085)** ayarını yazar ve yönetici olarak başlatır *(çıkan Windows UAC onayına **Evet** de)*.
   - Wallpaper Engine'ı bulup **Deskbar**'ı otomatik yükler.
3. Wallpaper Engine → **Installed** → **Deskbar** → **OK**.
4. Akıcı animasyon için: Wallpaper Engine → **Settings → Performance → FPS** değerini **`60` veya `144`** yap *(tam ekran oyunlarda `pause` açık olduğu için oyunda FPS düşürmez)*.

## Kaldırmak İçin
`helper\uninstall.cmd` dosyasına çift tıkla.
