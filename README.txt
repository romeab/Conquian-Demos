CONQUIAN — TABLE LEDGER (DEMO)

Open index.html in a modern browser to explore the local demo. It includes sample players, two lobbies, approved and pending games, sample debts, a pending payment, and a reset-demo control in the header.

The demo stores changes in this browser's localStorage. It does not provide real authentication, shared multi-device synchronization, secure financial privacy, or actual payment processing. Approval buttons simulate other players and are for workflow testing only. Do not enter real financial or personal information.

For a more reliable local preview, serve this folder over localhost (for example: python -m http.server 8000) and open http://localhost:8000. The included service worker can then be registered by the browser.

The supabase/ folder contains the backend schema and setup guide. The PWA is not connected to a live Supabase project yet.
