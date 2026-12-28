#!/usr/bin/env python3
"""openskylight-import-skylight — import family data from a Skylight (ourskylight.com)
account into an OpenSkyLight SQLite database.

Reads a JSON dump produced by the pyskylight CLI (or any JSON:API-shaped dump of
the Skylight private API) and maps it into OpenSkyLight's schema: people, chores,
lists, recipes, meal plan, rewards, reminders.

Usage:
  openskylight-import-skylight --dump skylight-dump.json [--db PATH] [--dry-run]
  openskylight-import-skylight --dump-dir ./skylight-json/ [--db PATH] [--dry-run]

The dump file should contain a single JSON object with these keys (all optional):
  frames, categories, chores, lists, list_items, meal_categories, recipes,
  sittings, rewards, reward_points, nudges, messages

Each value is either a JSON:API list ({"data": [...]}) or a bare array of
resource objects. Resource objects may be flat (attributes at top level) or
JSON:API-shaped ({"id", "type", "attributes", "relationships"}).

To produce a dump with pyskylight:
  skylight frames                                        > frames.json
  skylight categories    --frame $SKYLIGHT_FRAME_ID      > categories.json
  skylight chores        --frame $SKYLIGHT_FRAME_ID      > chores.json
  skylight lists         --frame $SKYLIGHT_FRAME_ID      > lists.json
  skylight recipes       --frame $SKYLIGHT_FRAME_ID      > recipes.json
  skylight plan          --frame $SKYLIGHT_FRAME_ID      > sittings.json
  skylight rewards       --frame $SKYLIGHT_FRAME_ID      > rewards.json
  skylight members       --frame $SKYLIGHT_FRAME_ID      > members.json

Then merge them:
  python3 -c "import json,glob; print(json.dumps({f.split('/')[-1].split('.')[0]: json.load(open(f)) for f in glob.glob('*.json')}))" > skylight-dump.json

Environment:
  OSL_DB_PATH   path to the SQLite database
                (default WALL_DB_PATH, declared in wall.json and inlined by
                build.sh into the generated scripts/openskylight-import-skylight)

This file is the SOURCE of the generated artifact: build.sh inlines wall.json's
facts as WALL_* constants ahead of it. Edit this file and wall.json, not the
generated scripts/openskylight-import-skylight.

The import is additive: it inserts new rows and does not touch existing ones.
A --dry-run prints every row that would be inserted without writing anything.
Credentials, PINs, and pairing tokens are never part of a Skylight dump and are
never imported — they are machine-specific and must be re-entered on the new
system, same as OpenSkyLight's own backup format.
"""

import argparse
import json
import os
import sqlite3
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

# ── UUIDv7 (matches OpenSkyLight's @shared/uuid) ──────────────────────────

def uuidv7() -> str:
    """Generate a UUIDv7 string (time-ordered, monotonic)."""
    now_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
    rand_a = uuid.uuid4().int & 0xFFF
    rand_b = uuid.uuid4().int & 0x3FFFFFFFFFFFFFFF
    value = (
        ((now_ms & 0xFFFFFFFFFFFF) << 80)
        | (0x7 << 76)
        | (rand_a << 64)
        | (0b10 << 62)
        | rand_b
    )
    return str(uuid.UUID(int=value))

# ── JSON:API helpers ──────────────────────────────────────────────────────

def extract_resources(payload):
    """Normalize a JSON:API payload or bare array into a list of flat dicts.

    Each returned dict has: id, type, and all attributes flattened to top level,
    plus a '_relationships' key with the raw relationships dict.
    """
    if payload is None:
        return []
    if isinstance(payload, list):
        items = payload
    elif isinstance(payload, dict):
        items = payload.get("data", [])
        if isinstance(items, dict):
            items = [items]
    else:
        return []

    result = []
    for item in items:
        if not isinstance(item, dict):
            continue
        attrs = item.get("attributes") or {}
        flat = {"id": str(item.get("id", "")), "type": item.get("type", "")}
        # Flatten attributes to top level
        for k, v in attrs.items():
            flat[k] = v
        # Also keep top-level fields that aren't attributes (some endpoints
        # return flat objects without JSON:API wrapping)
        for k, v in item.items():
            if k not in ("attributes", "relationships") and k not in flat:
                flat[k] = v
        flat["_relationships"] = item.get("relationships") or {}
        result.append(flat)
    return result


def related_id(resource, name):
    """Extract a to-one relationship id from a flattened resource."""
    rels = resource.get("_relationships", {})
    rel = rels.get(name) or {}
    data = rel.get("data") or {}
    rid = data.get("id")
    return str(rid) if rid is not None else None


def attr(resource, *names, default=None):
    """Get the first non-null attribute from a list of possible names."""
    for name in names:
        val = resource.get(name)
        if val is not None:
            return val
    return default

# ── Field mapping helpers ─────────────────────────────────────────────────

def map_list_kind(skylight_kind):
    """Map Skylight list kind to OpenSkyLight list kind enum."""
    if not skylight_kind:
        return "custom"
    k = str(skylight_kind).lower()
    if k in ("shopping", "grocery", "groceries"):
        return "grocery"
    if k in ("task", "todo", "to-do", "to_do"):
        return "todo"
    return "custom"


def map_meal_slot(category_label):
    """Map a Skylight meal category label to OpenSkyLight's slot enum."""
    if not category_label:
        return "dinner"
    label = str(category_label).lower().strip()
    if "breakfast" in label:
        return "breakfast"
    if "lunch" in label:
        return "lunch"
    if "snack" in label:
        return "snack"
    return "dinner"


def map_routine(start_time):
    """Guess OpenSkyLight routine enum from a Skylight start_time (HH:MM)."""
    if not start_time:
        return None
    try:
        hour = int(str(start_time).split(":")[0])
    except (ValueError, IndexError):
        return None
    if 5 <= hour < 12:
        return "morning"
    if 12 <= hour < 17:
        return "afternoon"
    return "evening"


def map_person_role(resource):
    """Map Skylight category/member role to OpenSkyLight's parent/child enum."""
    role = attr(resource, "role", "type")
    is_child = attr(resource, "is_child", "child")
    if is_child is True or (role and str(role).lower() in ("child", "kid")):
        return "child"
    return "parent"


def normalize_color(color, default="#0091FF"):
    """Ensure color is a valid hex string."""
    if not color:
        return default
    c = str(color).strip()
    if not c.startswith("#"):
        c = "#" + c
    return c


def parse_date(val):
    """Extract YYYY-MM-DD from various date formats."""
    if not val:
        return None
    s = str(val)
    # ISO date or datetime — take first 10 chars
    if len(s) >= 10 and s[4] == "-" and s[7] == "-":
        return s[:10]
    return None


def parse_time(val):
    """Extract HH:MM from various time formats."""
    if not val:
        return None
    s = str(val)
    # HH:MM or HH:MM:SS
    parts = s.split(":")
    if len(parts) >= 2:
        try:
            h = int(parts[0])
            m = int(parts[1])
            return f"{h:02d}:{m:02d}"
        except ValueError:
            return None
    return None

# ── The importer ──────────────────────────────────────────────────────────

class SkylightImporter:
    def __init__(self, db_path, dry_run=False):
        self.db_path = db_path
        self.dry_run = dry_run
        self.conn = None
        # ID mapping tables: skylight_id → openskylight_uuid
        self.person_ids = {}     # category_id → person uuid
        self.list_ids = {}       # list_id → list uuid
        self.recipe_ids = {}     # recipe_id → recipe uuid
        self.chore_ids = {}      # chore_id → chore uuid
        self.meal_cat_map = {}   # meal_category_id → slot enum
        self.now = datetime.now(timezone.utc).isoformat()
        self.plan = []           # dry-run records

    def connect(self):
        self.conn = sqlite3.connect(self.db_path)
        self.conn.execute("PRAGMA foreign_keys = ON")

    def close(self):
        if self.conn:
            self.conn.close()

    def record(self, table, action, detail):
        """Record a plan entry (for dry-run) or execute (for real run)."""
        self.plan.append({"table": table, "action": action, "detail": detail})

    def insert(self, table, row):
        """Insert a row and record it in the plan."""
        cols = list(row.keys())
        placeholders = ", ".join("?" * len(cols))
        sql = f"INSERT INTO {table} ({', '.join(cols)}) VALUES ({placeholders})"
        self.record(table, "insert", row)
        if not self.dry_run:
            self.conn.execute(sql, [row[c] for c in cols])

    # ── Import steps (in FK-safe order) ──────────────────────────────────

    def import_people(self, categories):
        """Import Skylight categories (family profiles) as OpenSkyLight people."""
        for i, cat in enumerate(categories):
            sk_id = cat["id"]
            name = attr(cat, "label", "name", "summary")
            if not name:
                continue
            person_id = uuidv7()
            self.person_ids[sk_id] = person_id
            self.insert("people", {
                "id": person_id,
                "name": str(name),
                "color": normalize_color(attr(cat, "color")),
                "role": map_person_role(cat),
                "avatar_path": attr(cat, "avatar", "avatar_url", "avatarPath"),
                "birthday": attr(cat, "birthday"),
                "birth_year": attr(cat, "birth_year", "birthYear"),
                "sort_order": i,
                "created_at": self.now,
                "deleted_at": None,
            })

    def import_lists(self, lists):
        """Import Skylight lists."""
        for i, lst in enumerate(lists):
            sk_id = lst["id"]
            name = attr(lst, "label", "name", "summary")
            if not name:
                continue
            list_id = uuidv7()
            self.list_ids[sk_id] = list_id
            self.insert("lists", {
                "id": list_id,
                "name": str(name),
                "color": normalize_color(attr(lst, "color")),
                "kind": map_list_kind(attr(lst, "kind", "type")),
                "sort_order": i,
                "deleted_at": None,
            })

    def import_list_items(self, list_items, lists):
        """Import Skylight list items."""
        for i, item in enumerate(list_items):
            text = attr(item, "label", "text", "name", "summary")
            if not text:
                continue
            # Find parent list id
            parent_sk_id = (
                related_id(item, "list")
                or attr(item, "list_id", "listId")
            )
            if not parent_sk_id or parent_sk_id not in self.list_ids:
                continue
            checked = bool(attr(item, "completed", "checked", default=False))
            person_sk_id = attr(item, "category_id", "categoryId", "assignee_id")
            self.insert("list_items", {
                "id": uuidv7(),
                "list_id": self.list_ids[parent_sk_id],
                "text": str(text),
                "checked": 1 if checked else 0,
                "checked_at": self.now if checked else None,
                "person_id": self.person_ids.get(str(person_sk_id)) if person_sk_id else None,
                "sort_order": i,
                "created_at": self.now,
            })

    def import_recipes(self, recipes):
        """Import Skylight recipes."""
        for recipe in recipes:
            sk_id = recipe["id"]
            title = attr(recipe, "summary", "name", "title", "label")
            if not title:
                continue
            recipe_id = uuidv7()
            self.recipe_ids[sk_id] = recipe_id
            ingredients = attr(recipe, "ingredients")
            if ingredients and not isinstance(ingredients, str):
                ingredients = json.dumps(ingredients)
            tags = attr(recipe, "tags")
            if tags and not isinstance(tags, str):
                tags = json.dumps(tags)
            self.insert("recipes", {
                "id": recipe_id,
                "title": str(title),
                "ingredients": ingredients,
                "instructions": attr(recipe, "description", "instructions"),
                "image_path": attr(recipe, "image_url", "imagePath", "image"),
                "tags": tags,
                "created_at": self.now,
                "deleted_at": None,
            })

    def import_meal_categories(self, meal_categories):
        """Build the meal category id → slot enum mapping."""
        for cat in meal_categories:
            sk_id = cat["id"]
            label = attr(cat, "label", "name")
            self.meal_cat_map[sk_id] = map_meal_slot(label)

    def import_sittings(self, sittings):
        """Import Skylight meal plan sittings as OpenSkyLight mealSlots."""
        for i, sitting in enumerate(sittings):
            # Date: from instances array or flat date field
            instances = attr(sitting, "instances")
            if isinstance(instances, list) and instances:
                date = parse_date(instances[0])
            else:
                date = parse_date(attr(sitting, "date"))
            if not date:
                continue

            # Slot: from meal category
            cat_sk_id = (
                related_id(sitting, "meal_category")
                or attr(sitting, "meal_category_id", "mealCategoryId")
            )
            slot = self.meal_cat_map.get(str(cat_sk_id), "dinner")

            # Recipe: from relationship or flat field
            recipe_sk_id = (
                related_id(sitting, "meal_recipe")
                or attr(sitting, "meal_recipe_id", "recipe_id", "recipeId")
            )
            recipe_id = self.recipe_ids.get(str(recipe_sk_id)) if recipe_sk_id else None

            free_text = attr(sitting, "notes", "free_text", "freeText")

            self.insert("meal_slots", {
                "id": uuidv7(),
                "date": date,
                "slot": slot,
                "recipe_id": recipe_id,
                "free_text": free_text,
                "sort_order": i,
            })

    def import_chores(self, chores):
        """Import Skylight chores."""
        for i, chore in enumerate(chores):
            sk_id = attr(chore, "chore_id", "choreId") or chore["id"]
            title = attr(chore, "summary", "title", "label", "name")
            if not title:
                continue

            # Skip duplicate chore groups (Skylight returns one row per occurrence)
            if sk_id in self.chore_ids:
                continue

            chore_id = uuidv7()
            self.chore_ids[sk_id] = chore_id

            # Assignee: Skylight uses category_id for the assigned family member
            person_sk_id = attr(chore, "category_id", "categoryId", "assignee_id", "assigneeId")
            person_id = self.person_ids.get(str(person_sk_id)) if person_sk_id else None

            # Recurrence
            rrule = attr(chore, "recurrence_set", "recurrenceSet", "rrule")
            is_routine = bool(attr(chore, "routine", default=False))
            start_time = attr(chore, "start_time", "startTime")
            routine = map_routine(start_time) if is_routine else None

            # Up for grabs
            up_for_grabs = bool(attr(chore, "up_for_grabs", "upForGrabs", default=False))

            self.insert("chores", {
                "id": chore_id,
                "title": str(title),
                "icon": attr(chore, "icon", "emoji"),
                "person_id": None if up_for_grabs else person_id,
                "rotation_person_ids": None,
                "assignee_ids": None,
                "stars_value": int(attr(chore, "points", "stars", default=1) or 1),
                "schedule_rrule": rrule,
                "due_date": parse_date(attr(chore, "start", "due_date", "dueDate")),
                "routine": routine,
                "up_for_grabs": 1 if up_for_grabs else 0,
                "repeat_after": 0,
                "recur_from": None,
                "recur_delay_days": 1,
                "active": 1,
                "sort_order": i,
                "created_at": self.now,
                "deleted_at": None,
            })

            # If this occurrence is marked completed, record a completion
            completed = bool(attr(chore, "completed", default=False))
            if completed and person_id:
                due_date = parse_date(attr(chore, "start", "due_date", "dueDate"))
                if due_date:
                    completion_id = uuidv7()
                    stars = int(attr(chore, "points", "stars", default=1) or 1)
                    self.insert("chore_completions", {
                        "id": completion_id,
                        "chore_id": chore_id,
                        "person_id": person_id,
                        "due_date": due_date,
                        "completed_at": self.now,
                        "stars_awarded": stars,
                    })
                    # Also record the star ledger entry
                    self.insert("star_ledger", {
                        "id": uuidv7(),
                        "person_id": person_id,
                        "delta": stars,
                        "reason": "chore",
                        "ref_id": completion_id,
                        "created_at": self.now,
                    })

    def import_rewards(self, rewards):
        """Import Skylight rewards."""
        for i, reward in enumerate(rewards):
            title = attr(reward, "summary", "title", "label", "name")
            if not title:
                continue
            cost = attr(reward, "points", "cost", "cost_stars", "costStars", default=0)
            self.insert("rewards", {
                "id": uuidv7(),
                "title": str(title),
                "icon": attr(reward, "icon", "emoji"),
                "cost_stars": int(cost or 0),
                "active": 1,
                "sort_order": i,
                "deleted_at": None,
            })

    def import_reward_points(self, reward_points):
        """Import Skylight reward point balances as starLedger entries."""
        for rp in reward_points:
            person_sk_id = attr(rp, "category_id", "categoryId", "user_id", "userId")
            if not person_sk_id or str(person_sk_id) not in self.person_ids:
                continue
            points = attr(rp, "points", "balance", "total", default=0)
            if not points:
                continue
            self.insert("star_ledger", {
                "id": uuidv7(),
                "person_id": self.person_ids[str(person_sk_id)],
                "delta": int(points),
                "reason": "manual_adjust",
                "ref_id": None,
                "created_at": self.now,
            })

    def import_nudges(self, nudges):
        """Import Skylight nudges as OpenSkyLight reminders."""
        for i, nudge in enumerate(nudges):
            title = attr(nudge, "summary", "title", "label", "name")
            if not title:
                continue
            person_sk_id = attr(nudge, "category_id", "categoryId")
            person_id = self.person_ids.get(str(person_sk_id)) if person_sk_id else None
            self.insert("reminders", {
                "id": uuidv7(),
                "title": str(title),
                "person_id": person_id,
                "anchor_date": parse_date(attr(nudge, "date", "start", "anchor_date")) or "2000-01-01",
                "at_time": parse_time(attr(nudge, "time", "at_time", "start_time")) or "09:00",
                "schedule_rrule": attr(nudge, "recurrence_set", "recurrenceSet", "rrule"),
                "active": 1,
                "sort_order": i,
                "created_at": self.now,
                "deleted_at": None,
            })

    def import_messages(self, messages):
        """Import Skylight message captions as OpenSkyLight text messages.

        Skylight photos themselves live on Skylight's CDN and are not copied —
        only the caption text becomes an OpenSkyLight message. Photo files can
        be downloaded separately and uploaded to the configured WebDAV folder.
        """
        for msg in messages:
            body = attr(msg, "caption", "body", "text", "message", "summary")
            if not body:
                continue
            person_sk_id = attr(msg, "category_id", "categoryId", "user_id", "userId", "author_id")
            person_id = self.person_ids.get(str(person_sk_id)) if person_sk_id else None
            created = attr(msg, "created_at", "createdAt", "timestamp")
            self.insert("messages", {
                "id": uuidv7(),
                "body": str(body),
                "person_id": person_id,
                "scheduled_for": None,
                "created_at": created or self.now,
                "dismissed_at": None,
                "deleted_at": None,
            })

    # ── Main import ──────────────────────────────────────────────────────

    def run(self, dump):
        """Run the full import from a parsed dump dict."""
        self.connect()
        try:
            categories = extract_resources(dump.get("categories") or dump.get("members"))
            lists = extract_resources(dump.get("lists"))
            list_items = extract_resources(dump.get("list_items"))
            recipes = extract_resources(dump.get("recipes"))
            meal_categories = extract_resources(dump.get("meal_categories"))
            sittings = extract_resources(dump.get("sittings") or dump.get("plan"))
            chores = extract_resources(dump.get("chores"))
            rewards = extract_resources(dump.get("rewards"))
            reward_points = extract_resources(dump.get("reward_points"))
            nudges = extract_resources(dump.get("nudges"))
            messages = extract_resources(dump.get("messages"))

            # FK-safe order
            self.import_people(categories)
            self.import_lists(lists)
            self.import_list_items(list_items, lists)
            self.import_recipes(recipes)
            self.import_meal_categories(meal_categories)
            self.import_sittings(sittings)
            self.import_chores(chores)
            self.import_rewards(rewards)
            self.import_reward_points(reward_points)
            self.import_nudges(nudges)
            self.import_messages(messages)

            if not self.dry_run:
                self.conn.commit()
        except Exception:
            if self.conn and not self.dry_run:
                self.conn.rollback()
            raise
        finally:
            self.close()

        return self.plan

# ── Dump loading ──────────────────────────────────────────────────────────

def load_dump(args):
    """Load the Skylight dump from a file or directory."""
    if args.dump:
        with open(args.dump) as f:
            return json.load(f)
    if args.dump_dir:
        dump = {}
        dir_path = Path(args.dump_dir)
        for json_file in sorted(dir_path.glob("*.json")):
            key = json_file.stem
            with open(json_file) as f:
                dump[key] = json.load(f)
        return dump
    return {}

# ── Entry point ───────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description="Import Skylight (ourskylight.com) data into OpenSkyLight"
    )
    parser.add_argument("--dump", help="Path to a merged JSON dump file")
    parser.add_argument("--dump-dir", help="Directory of per-endpoint JSON files")
    parser.add_argument("--db", default=os.environ.get(
        "OSL_DB_PATH", os.path.expanduser(WALL_DB_PATH)
    ), help="Path to the OpenSkyLight SQLite database (default: wall.json's db_path)")
    parser.add_argument("--dry-run", action="store_true",
                        help="Print what would be imported without writing")
    args = parser.parse_args()

    if not args.dump and not args.dump_dir:
        parser.error("either --dump or --dump-dir is required")

    dump = load_dump(args)
    if not dump:
        print("openskylight-import-skylight: empty dump, nothing to import", file=sys.stderr)
        sys.exit(1)

    db_path = os.path.expanduser(args.db)
    if not args.dry_run and not os.path.exists(db_path):
        print(f"openskylight-import-skylight: database not found at {db_path}", file=sys.stderr)
        print("  Run OpenSkyLight once first to create the database, or pass --db PATH", file=sys.stderr)
        sys.exit(1)

    importer = SkylightImporter(db_path, dry_run=args.dry_run)
    plan = importer.run(dump)

    if args.dry_run:
        print(f"DRY RUN — {len(plan)} rows would be inserted:\n")
        # Group by table
        by_table = {}
        for entry in plan:
            by_table.setdefault(entry["table"], []).append(entry)
        for table, entries in sorted(by_table.items()):
            print(f"  {table}: {len(entries)} rows")
            for e in entries[:5]:
                detail = {k: v for k, v in e["detail"].items() if v is not None}
                print(f"    {json.dumps(detail, default=str)}")
            if len(entries) > 5:
                print(f"    ... and {len(entries) - 5} more")
        print(f"\nRun without --dry-run to write to {db_path}")
    else:
        by_table = {}
        for entry in plan:
            by_table.setdefault(entry["table"], []).append(entry)
        total = sum(len(v) for v in by_table.values())
        print(f"Imported {total} rows into {db_path}:")
        for table, entries in sorted(by_table.items()):
            print(f"  {table}: {len(entries)}")


if __name__ == "__main__":
    main()
