# Dashboard numbers (optional)

Press **Option + Shift + H** to open the dashboard. The calendar, tasks, meetings and threads depend on your local data and permissions. To add numbers from a service you run, put the following settings in `~/.config/open-jarvis/jarvis.env` and restart Jarvis.

```
JARVIS_DASHBOARD_URL="https://your-endpoint.example/dashboard"
JARVIS_DASHBOARD_TOKEN="a long random string"
```

Jarvis sends `GET` with `Authorization: Bearer <token>` every two minutes while the dashboard is open. This example uses fictitious data. Every section is optional, and a section can be `{"error": "..."}` on its own.

```json
{
  "email": {
    "sentToday": 12, "sentWeek": 300, "repliesWeek": 3, "bouncesWeek": 1, "activeLeads": 40,
    "sentByDay": {"2026-12-16": 12},
    "replies": [{"from_email": "dana@example.com", "subject": "Re: intro", "snippet": "sure", "intent": "interested", "received_at": "2026-12-16T10:00:00Z"}]
  },
  "approvals": {"waiting": 2, "items": [{"id": "1", "kind": "email", "summary": "Reply to Dana"}]},
  "investors": {
    "measured": true, "contacted": 40, "replied": 6, "interested": 2, "needsApproval": 1,
    "recent": [{"name": "Sam Lee", "firm": "Example Ventures", "status": "replied", "summary": "Wants the deck", "url": "https://example.com"}]
  }
}
```

Use a token with read access only. Jarvis reads this endpoint. Asking for a draft hands the reply to your back office, which may have separate permission to send mail. Review drafts and tool access yourself.
