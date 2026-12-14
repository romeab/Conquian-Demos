"""Shared setup for the browser tests.

Usage: python3 tests/browser/<test>.py [path/to/index.html] [screenshot-folder]
Both arguments are optional: the app defaults to the repo's index.html and
screenshots go to tests/browser/screenshots/ (ignored by git).
Set CHROMIUM_PATH to use a specific Chrome/Chromium binary.
"""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(HERE, '..', '..', 'index.html')
URL = 'file://' + os.path.normpath(APP)
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, 'screenshots')
os.makedirs(OUT, exist_ok=True)


def launch(p):
    """Headless Chromium; honours CHROMIUM_PATH if set."""
    opts = {'args': ['--no-sandbox']}
    if os.environ.get('CHROMIUM_PATH'):
        opts['executable_path'] = os.environ['CHROMIUM_PATH']
    return p.chromium.launch(**opts)
