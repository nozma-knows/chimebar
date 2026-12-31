"""Validate an update feed before inserting it into the signed app bundle."""
import sys
from urllib.parse import urlsplit

url = sys.argv[1]
parts = urlsplit(url)
if (parts.scheme != "https" or not parts.hostname or parts.username is not None
        or parts.password is not None or parts.query or parts.fragment
        or not parts.path.endswith("/appcast.xml") or "\\" in url
        or any(ord(c) <= 32 for c in url)):
    sys.exit("Expected an HTTPS URL ending in /appcast.xml without credentials, query or fragment")
