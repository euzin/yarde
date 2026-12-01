# names.sh — every yarde-specific name, in one place. Sourced first by bin/yarde.
# Nothing here may collide with another container manager on the same Mac.

YARDE_PREFIX="yarde-"            # container name = prefix + service name; volumes must start with it too
NETWORK="yardenet"
CONF_LABEL="yarde.conf"          # container label carrying the hash of the run flags
LOG_TAG="[yarde]"                # also filtered on by extension/host/yarde_host.py
EXT_HOST_NAME="com.yarde.host"   # also in extension/panel.js
