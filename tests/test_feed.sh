#!/bin/bash
# Run the daemon against loopback only, including on machines with real alerts enabled.
exec python3 "$(dirname "$0")/feed_fixture.py"
