#!/bin/bash

LEVEL=${1:-debug}

echo "Tailing logs for subsystem: sa.drivetek.connect.PacketTunnel (level: $LEVEL)"
echo "Press Ctrl+C to stop"
echo ""

log stream --predicate 'subsystem == "sa.drivetek.connect" OR subsystem == "sa.drivetek.connect.PacketTunnel"' --level $LEVEL --style compact
