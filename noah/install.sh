#!/usr/bin/env bash
# Build and install the AirBeam HAL plugin and the homepod-keeper LaunchAgent.
# Restarts coreaudiod, so audio drops for a few seconds.
# usage: noah/install.sh [latency_frames]   (default 0: measured ~200 ms total vs ~520 ms at 11025)
set -e
cd "$(dirname "$0")/.."
LAT="${1:-0}"
LABEL=com.noahairmet.homepod-default
AGENT=~/Library/LaunchAgents/$LABEL.plist

cmake -S . -B build -GNinja -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_CXX_FLAGS="-DAIRBEAM_DEFAULT_LATENCY=$LAT" >/dev/null
cmake --build build --target AirBeamASP | tail -1
# The keeper lives on the internal disk: this repo's volume isn't always
# mounted (or readable by launchd) yet at login.
swiftc -O noah/homepod-keeper.swift -o ~/.local/bin/homepod-keeper

D=/Library/Audio/Plug-Ins/HAL/AirBeamASP.driver
sudo rm -rf "$D" && sudo cp -r build/source/AirBeamASP/AirBeamASP.driver "$D"
sudo codesign --force --deep -s - "$D" 2>/dev/null
sudo killall coreaudiod

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
while launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; do sleep 0.2; done
cp noah/$LABEL.plist "$AGENT"
launchctl bootstrap "gui/$(id -u)" "$AGENT"
echo "installed with latency $LAT frames"
