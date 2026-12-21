"""Read-only source-lifetime check; never confuse failed polling with closure."""
import json
import sys
import time

def source_present(inventory, url, now, remembered=None):
    if not url or not isinstance(inventory, dict):
        return None
    if now - float(inventory.get('updated_at', 0)) > 90:
        return None
    tabs = inventory.get('tabs')
    if not isinstance(tabs, list):
        return None
    # The active inventory target includes the stable window ID when resolved.
    target = remembered or inventory.get('active') or inventory.get('recent_active') or {}
    matches = [tab for tab in tabs if tab.get('url') == url]
    if target.get('url') == url and target.get('window_id'):
        matches = [tab for tab in matches if tab.get('browser') == target.get('browser')
                   and tab.get('window_id') == target.get('window_id')]
    return bool(matches)

if __name__ == '__main__':
    try:
        remembered = None
        if len(sys.argv) > 3:
            try:
                remembered = json.load(open(sys.argv[3]))
            except (OSError, ValueError):
                pass
        result = source_present(json.load(open(sys.argv[1])), sys.argv[2], time.time(), remembered)
    except (OSError, ValueError, TypeError, IndexError):
        result = None
    print(json.dumps(result))
