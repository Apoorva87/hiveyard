"""Bounded local-calendar buckets for the activity dashboard."""
from collections import defaultdict
from datetime import datetime, time, timedelta, timezone
import json


class UsageHistory:
    def __init__(self, now=None):
        self.now = datetime.now().timestamp() if now is None else now
        today = datetime.fromtimestamp(self.now).date()
        first = today - timedelta(days=29)
        dates = [first + timedelta(days=i) for i in range(31)]
        starts = [int(datetime.combine(day, time.min).timestamp()) for day in dates]
        self.start = starts[0]
        self.days = {}
        for day, start, end in zip(dates, starts, starts[1:]):
            labels = [datetime.fromtimestamp(t, timezone.utc).astimezone().strftime("%H:%M %Z")
                      for t in range(start, min(end, int(self.now) + 1), 3600)]
            self.days[day.isoformat()] = (start, labels)
        self.points = defaultdict(lambda: [0, 0])
        self.undated = defaultdict(lambda: [0, 0])
        self.warnings = []

    def add(self, stamp, model, total, net):
        if not total:
            return
        model = model.strip() if isinstance(model, str) and model.strip() else "Unreported model"
        if isinstance(stamp, str):
            try:
                parsed = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
                stamp = parsed.timestamp() if parsed.tzinfo else None
            except (ValueError, OverflowError, OSError):
                stamp = None
        if not isinstance(stamp, (int, float)) or isinstance(stamp, bool):
            bucket = self.undated[model]
        elif self.start <= stamp <= self.now:
            day = datetime.fromtimestamp(stamp).date().isoformat()
            hour = int((stamp - self.days[day][0]) // 3600)
            bucket = self.points[day, hour, model]
        else:
            return
        bucket[0] += total
        bucket[1] += net

    def json(self):
        data = {
            "days": [{"date": day, "hours": labels} for day, (_, labels) in self.days.items()],
            "points": [[*key, *counts] for key, counts in sorted(self.points.items())],
            "undated": [[model, *counts] for model, counts in sorted(self.undated.items())],
            "warnings": sorted(set(self.warnings)),
        }
        # A model identifier is untrusted even inside a non-executable script element.
        return json.dumps(data, separators=(",", ":")).replace("<", "\\u003c")
