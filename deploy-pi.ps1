#!/usr/bin/env pwsh
# Deploys everything to the Pianoteq Pi: Pi config (pi/) and the PWA image, without a registry.
# After this the PWA is at http://retropie.local (nginx proxies /jsonrpc to Pianoteq on :8081).
param(
    [string]$PiHost = "retropie",
    [string]$Version = "0.0.0-local",
    [switch]$SkipImage
)
$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot

Write-Host "🔧 Pi config" -ForegroundColor Cyan
ssh $PiHost "mkdir -p /tmp/pianoteq-deploy"
scp -q pi/setup.sh pi/pianoteq.service pi/pianoteq-headless.sh pi/piano-mdns.sh pi/piano-mdns.service pi/triggerhappy-volume.conf pi/triggerhappy-override.conf pi/snd-aloop-modprobe.conf pi/snd-aloop-modules.conf pi/pianoteq-stream.py pi/pianoteq-stream.service pi/wifi-powersave-off.conf pi/pianoteq-usb-audio.rules "${PiHost}:/tmp/pianoteq-deploy/"
ssh $PiHost "sh /tmp/pianoteq-deploy/setup.sh"

if ($SkipImage) { return }

Write-Host "📦 Building arm64 image" -ForegroundColor Cyan
docker build --platform linux/arm64 --build-arg VERSION=$Version -t pianoteq-pwa:pi .

Write-Host "🚚 Shipping image" -ForegroundColor Cyan
$tar = Join-Path ([IO.Path]::GetTempPath()) "pianoteq-pwa-pi.tar"
docker save -o $tar pianoteq-pwa:pi
scp -q $tar "${PiHost}:/tmp/pianoteq-deploy/"
Remove-Item $tar
ssh $PiHost @"
sudo docker load -i /tmp/pianoteq-deploy/pianoteq-pwa-pi.tar &&
sudo docker rm -f pianoteq-pwa >/dev/null 2>&1;
sudo docker run -d --name pianoteq-pwa --restart unless-stopped -p 80:80 --add-host pianoteq:host-gateway pianoteq-pwa:pi &&
sudo docker image prune -f >/dev/null &&
rm -rf /tmp/pianoteq-deploy
"@

Write-Host "✅ http://$PiHost.local" -ForegroundColor Green
