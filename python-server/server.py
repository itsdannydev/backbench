#!/usr/bin/env python3
"""
Backbench Bingo - tiny multiplayer server (Python 3 standard library only).

    python server.py          # serves on port 8000
    python server.py 9000     # custom port

Friends on your hotspot open http://<your-ip>:<port> in their browser.
"""
import json
import os
import random
import secrets
import socket
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
INDEX = os.path.join(HERE, "index.html")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8000

MIN_N, MAX_N = 5, 10
MIN_PLAYERS = 2
DEFAULT_MAX_PLAYERS = 10    # recommended for phones on a local network
MAX_PLAYERS_LIMIT = 30      # highest "max players" before a game is chosen
MIN_TURN_TIME, MAX_TURN_TIME = 5, 60
DEFAULT_TURN_TIME = 10      # seconds a player has to call a number
TURN_GRACE = 0.5            # allowance for network delay before auto-picking
BUZZ_COOLDOWN = 3           # seconds between buzzes from the same player
BUZZ_BONUS = 5              # extra seconds the first buzz of a turn gives
MAX_WAITING = 12            # join requests waiting for the host at once
OFFLINE_AFTER = 6           # seconds without a poll -> player counts as offline
OFFLINE_GRACE = 5           # then this long to reconnect before losing out
WAITING_DROP_AFTER = 60     # join requests that stop polling are dropped
ROOM_IDLE_TTL = 3 * 3600    # idle rooms are deleted after 3 hours
# First app build whose client handles per-player "Back to room" and the
# start countdown. Clients send their build number with every request;
# 1.0.0 sent none (counted as 0). A feature that needs client support
# compares against the build that introduced it.
BACK_TO_ROOM_BUILD = 1
START_COUNTDOWN = 3         # wait this long for players still on results

GAMES = ("bingo", "tictactoe")  # ids of the games a host can pick
GAME_MAX_PLAYERS = {"bingo": 30, "tictactoe": 2}  # highest "max players" per game
GAME_NAMES = {"bingo": "Bingo", "tictactoe": "Tic-tac-toe"}

# Tic-tac-toe settings
TTT_MIN_SIZE, TTT_MAX_SIZE = 3, 7
TTT_MIN_ROUNDS, TTT_MAX_ROUNDS, TTT_DEFAULT_ROUNDS = 2, 10, 2
TTT_ROUND_PAUSE = 3         # seconds to show a finished round's board


GAME_TURN_TIME = {"bingo": 10, "tictactoe": 20}  # default seconds per turn per game


def default_turn_time_for(game):
    return GAME_TURN_TIME.get(game, DEFAULT_TURN_TIME)


def max_players_for(game):
    return GAME_MAX_PLAYERS.get(game, MAX_PLAYERS_LIMIT)


def recommended_max_for(game):
    """10 for phones on a local network, or less if the game allows fewer."""
    return min(DEFAULT_MAX_PLAYERS, max_players_for(game))

LOCK = threading.Lock()
ROOMS = {}


class GameError(Exception):
    def __init__(self, msg, status=400):
        super().__init__(msg)
        self.status = status


def now():
    return time.time()


# ---------------------------------------------------------------- helpers

def bad_name_char(c):
    """Control characters and invisible text-direction marks: they can flip how
    the rest of a line is shown, or make "Ann" and "Ann" count as different names."""
    o = ord(c)
    return (o <= 0x1F or 0x7F <= o <= 0x9F or o in (0x061C, 0x200E, 0x200F, 0xFEFF)
            or 0x202A <= o <= 0x202E or 0x2066 <= o <= 0x2069)


def clean_name(name):
    name = "".join(" " if bad_name_char(c) else c for c in str(name or ""))
    name = " ".join(name.split())[:16]
    if not name:
        raise GameError("Enter your name.")
    return name


def clean_settings(n, word):
    try:
        n = int(n)
    except (TypeError, ValueError):
        raise GameError("Grid size must be a number.")
    if not MIN_N <= n <= MAX_N:
        raise GameError(f"Grid size must be between {MIN_N} and {MAX_N}.")
    word = "".join(str(word or "").split()).upper()
    if not word and n == 5:
        word = "BINGO"
    if len(word) != n:
        raise GameError(f"The word must have exactly {n} letters (it has {len(word)}).")
    return n, word


def clean_turn_time(value):
    try:
        value = int(value)
    except (TypeError, ValueError):
        raise GameError("Turn time must be a number.")
    if not MIN_TURN_TIME <= value <= MAX_TURN_TIME:
        raise GameError(f"Turn time must be between {MIN_TURN_TIME} and {MAX_TURN_TIME} seconds.")
    return value


def clean_max(value, current_players=0, limit=MAX_PLAYERS_LIMIT):
    try:
        value = int(value)
    except (TypeError, ValueError):
        raise GameError("Max players must be a number.")
    if not MIN_PLAYERS <= value <= limit:
        if limit == MIN_PLAYERS:
            raise GameError(f"This game is for exactly {limit} players.")
        raise GameError(f"Max players must be between {MIN_PLAYERS} and {limit}.")
    if value < current_players:
        raise GameError(f"There are already {current_players} players in the room.")
    return value


def clean_ttt(size, win, rounds):
    try:
        size = int(size)
    except (TypeError, ValueError):
        raise GameError("Grid size must be a number.")
    if not TTT_MIN_SIZE <= size <= TTT_MAX_SIZE:
        raise GameError(f"Grid size must be between {TTT_MIN_SIZE} and {TTT_MAX_SIZE}.")
    try:
        win = int(win)
    except (TypeError, ValueError):
        raise GameError("Marks in a row must be a number.")
    if not 3 <= win <= size:
        raise GameError(f"Marks in a row must be between 3 and {size}.")
    try:
        rounds = int(rounds)
    except (TypeError, ValueError):
        rounds = None
    if rounds is None or not TTT_MIN_ROUNDS <= rounds <= TTT_MAX_ROUNDS or rounds % 2:
        raise GameError(f"Rounds must be an even number from {TTT_MIN_ROUNDS} to {TTT_MAX_ROUNDS}.")
    return size, win, rounds


def ttt_default_win(size):
    return 3 if size == 3 else 4


def ttt_cell_name(cell, size):
    """"B2"-style name of a tic-tac-toe cell: column letter, row number."""
    return chr(65 + cell % size) + str(cell // size + 1)


def ttt_win_line(cells, size, win, cell):
    """The run of equal marks through `cell` if it is at least `win` long."""
    mark = cells[cell]
    if mark is None:
        return None
    r0, c0 = divmod(cell, size)
    for dr, dc in ((0, 1), (1, 0), (1, 1), (1, -1)):
        run = [cell]
        for sign in (-1, 1):
            r, c = r0 + dr * sign, c0 + dc * sign
            while 0 <= r < size and 0 <= c < size and cells[r * size + c] == mark:
                run.append(r * size + c)
                r += dr * sign
                c += dc * sign
        if len(run) >= win:
            return sorted(run)
    return None


def purge_idle_rooms():
    t = now()
    for code in [c for c, r in ROOMS.items() if t - r["active"] > ROOM_IDLE_TTL]:
        del ROOMS[code]


def new_code():
    purge_idle_rooms()
    free = [str(i) for i in range(100, 1000) if str(i) not in ROOMS]
    if not free:
        raise GameError("All room codes are in use.", 503)
    return random.choice(free)


def new_player(name):
    return {
        "id": secrets.token_hex(4),
        "token": secrets.token_urlsafe(16),
        "name": name,
        "seen": now(),
        "left": False,
        "board": None,
        "rank": None,
        "pending": False,   # True while waiting for the host to accept
        "buzz": 0,          # times this player has been buzzed ("teacher's coming!")
        "buzz_from": None,  # name of whoever buzzed them last
        "buzzed_at": 0,     # when this player last buzzed someone (rate limit)
        "wins": 0,          # tic-tac-toe rounds won this match
        # Back in the room after the last game ("Back to room" / "Go now").
        # Everyone is reset to False when a game ends.
        "back": True,
        # The app build the player's client reported; 0 = sent nothing (1.0.0).
        "build": 0,
    }


def note_build(p, build):
    """Remembers the build a client reported (ignored if missing or garbled)."""
    try:
        b = int(build)
    except (TypeError, ValueError):
        return
    if b >= 0:
        p["build"] = b


def handles_back(p):
    """Whether the client handles per-player "Back to room" and the countdown."""
    return p["build"] >= BACK_TO_ROOM_BUILD


def get_room(code):
    room = ROOMS.get(str(code or "").strip())
    if not room:
        raise GameError("Room not found.", 404)
    return room


def get_player(room, token):
    for p in room["players"]:
        if p["token"] == token and not p["left"]:
            return p
    for p in room["waiting"]:
        if p["token"] == token:
            return p
    if token in room["denied"]:
        raise GameError(room["denied"][token], 403)
    raise GameError("You are not in this room.", 403)


def find_waiting(room, pid):
    for w in room["waiting"]:
        if w["id"] == pid:
            return w
    raise GameError("That join request is gone.")


def active_players(room):
    return [p for p in room["players"] if not p["left"]]


def purge_waiting(room):
    """Drop join requests from people who stopped polling (closed the page)."""
    t = now()
    stale = [w for w in room["waiting"] if t - w["seen"] > WAITING_DROP_AFTER]
    for w in stale:
        room["waiting"].remove(w)
    if stale:
        touch(room)


def require_host(room, p):
    if room["host"] != p["id"]:
        raise GameError("Only the host can do that.", 403)


def touch(room):
    room["v"] += 1
    room["active"] = now()


def log(room, msg):
    room["log"].append(msg)
    del room["log"][:-30]


def is_online(p):
    return not p["left"] and now() - p["seen"] < OFFLINE_AFTER


def is_lost(p):
    """Disconnected for longer than the grace period."""
    return not is_online(p) and now() - p["seen"] >= OFFLINE_AFTER + OFFLINE_GRACE


def competing(room):
    return [p for p in room["order"] if p["rank"] is None and not p["left"]]


def count_lines(board, called, n):
    """Complete rows + columns + diagonals on one board."""
    m = [[board[r * n + c] in called for c in range(n)] for r in range(n)]
    lines = sum(all(row) for row in m)
    lines += sum(all(m[r][c] for r in range(n)) for c in range(n))
    lines += all(m[i][i] for i in range(n))
    lines += all(m[i][n - 1 - i] for i in range(n))
    return lines


# ---------------------------------------------------------------- game flow

def advance_turn(room):
    """Move to the next competing player, preferring ones who are online."""
    order = room["order"]
    k = len(order)
    start = room["turn"]
    for want_online in (True, False):
        for step in range(1, k + 1):
            i = (start + step) % k
            p = order[i]
            if p["rank"] is None and not p["left"] and (not want_online or is_online(p)):
                room["turn"] = i
                room["turn_since"] = now()
                return


def finish_game(room):
    room["phase"] = "over"
    if room["game"] == "tictactoe":
        return ttt_finish(room)
    left = competing(room)
    ranked = sum(1 for p in room["order"] if p["rank"] is not None)
    # Lone player still in: they take the next place (e.g. 2nd in a 2-player game).
    if len(left) == 1 and ranked < 3:
        left[0]["rank"] = ranked + 1
    log(room, "Game over!")


def maybe_end_or_advance(room):
    ranked = sum(1 for p in room["order"] if p["rank"] is not None)
    if ranked >= 3 or len(competing(room)) <= 1:
        finish_game(room)
    else:
        advance_turn(room)


def skip_stuck_turn(room):
    """If the player whose turn it is has gone offline, skip them."""
    if room["phase"] != "playing":
        return
    cur = room["order"][room["turn"]]
    # Give a disconnected player OFFLINE_GRACE seconds to come back, counted
    # from when they were first seen offline (or from the turn's start).
    offline_since = max(room["turn_since"], cur["seen"] + OFFLINE_AFTER)
    stuck = cur["left"] or cur["rank"] is not None or (
        not is_online(cur) and now() - offline_since >= OFFLINE_GRACE)
    if stuck:
        before = room["turn"]
        advance_turn(room)
        if room["turn"] != before:
            log(room, f"{cur['name']} is offline - turn skipped")
            touch(room)


def auto_call_if_timed_out(room):
    """Out of time: call a random uncalled number for the current player."""
    if room["phase"] != "playing":
        return
    if now() - room["turn_since"] <= room["turn_time"] + TURN_GRACE:
        return
    if not is_online(room["order"][room["turn"]]):
        return  # disconnected players get skipped (skip_stuck_turn), not a random call
    n = room["n"]
    remaining = [x for x in range(1, n * n + 1) if x not in room["calledset"]]
    if remaining:
        call_number(room, room["order"][room["turn"]], random.choice(remaining), auto=True)
        touch(room)


def forfeit_if_disconnected(room):
    """Two players left and one has been disconnected for longer than the
    grace period: the one still connected wins."""
    if room["phase"] != "playing":
        return
    c = competing(room)
    if len(c) != 2:
        return
    lost = [p for p in c if is_lost(p)]
    if len(lost) != 1:
        return
    loser = lost[0]
    winner = c[0] if c[1] is loser else c[1]
    room["phase"] = "over"
    room["t_pause_since"] = None
    if room["game"] == "tictactoe":
        winner["rank"], loser["rank"] = 1, 2
    else:
        winner["rank"] = sum(1 for q in room["order"] if q["rank"] is not None) + 1
    room["forfeit"] = True
    log(room, f"{loser['name']} lost connection - {winner['name']} wins")
    log(room, "Game over!")
    touch(room)


def tick(room):
    """Time-based game rules; run on every request since there's no timer thread."""
    start_if_due(room)
    if champ_running(room):
        if room["phase"] == "playing":
            champ_tick(room)
        return
    forfeit_if_disconnected(room)
    if room["game"] == "tictactoe":
        ttt_next_round_if_due(room)
        ttt_auto_move_if_timed_out(room)
        return
    skip_stuck_turn(room)
    auto_call_if_timed_out(room)


# ---------------------------------------------------------------- tic-tac-toe

def ttt_start_round(room, rnd):
    size = room["t_size"]
    room.update(t_round=rnd, t_cells=[None] * (size * size), t_line=None, t_last=None,
                t_pause_since=None, turn=(rnd - 1) % 2, turn_since=now())
    starter = room["order"][room["turn"]]
    log(room, f"Round {rnd} of {room['t_rounds']} · {starter['name']} (X) starts")


def ttt_next_round_if_due(room):
    since = room["t_pause_since"]
    if room["phase"] != "playing" or since is None:
        return
    if now() - since < TTT_ROUND_PAUSE:
        return
    ttt_start_round(room, room["t_round"] + 1)
    touch(room)


def ttt_auto_move_if_timed_out(room):
    if room["phase"] != "playing" or room["t_pause_since"] is not None:
        return
    if now() - room["turn_since"] <= room["turn_time"] + TURN_GRACE:
        return
    empty = [i for i, v in enumerate(room["t_cells"]) if v is None]
    if empty:
        ttt_place(room, room["order"][room["turn"]], random.choice(empty), auto=True)
        touch(room)


def ttt_place(room, p, cell, auto=False):
    mark = "X" if room["order"].index(p) == (room["t_round"] - 1) % 2 else "O"
    room["t_cells"][cell] = mark
    room["t_last"] = cell
    name = ttt_cell_name(cell, room["t_size"])
    log(room, f"Time's up - {name} played for {p['name']}" if auto else f"{p['name']} played {name}")
    line = ttt_win_line(room["t_cells"], room["t_size"], room["t_win"], cell)
    if line is not None:
        p["wins"] += 1
        room["t_line"] = line
        log(room, f"{p['name']} wins round {room['t_round']}!")
        ttt_end_round(room)
    elif None not in room["t_cells"]:
        room["t_draws"] += 1
        log(room, f"Round {room['t_round']} is a draw")
        ttt_end_round(room)
    else:
        room["turn"] = 1 - room["turn"]
        room["turn_since"] = now()


def ttt_end_round(room):
    if room["t_round"] >= room["t_rounds"]:
        finish_game(room)
    else:
        room["t_pause_since"] = now()


def ttt_finish(room):
    room["t_pause_since"] = None
    in_game = [q for q in room["order"] if not q["left"]]
    if len(in_game) == 1:
        in_game[0]["rank"] = 1
        log(room, f"{in_game[0]['name']} wins - the other player left")
    elif len(in_game) == 2:
        a, b = in_game
        if a["wins"] == b["wins"]:
            a["rank"] = b["rank"] = 1
            log(room, f"Match drawn {a['wins']}–{b['wins']}")
        else:
            w, l = (a, b) if a["wins"] > b["wins"] else (b, a)
            w["rank"], l["rank"] = 1, 2
            log(room, f"{w['name']} wins the match {w['wins']}–{l['wins']}!")
    log(room, "Game over!")


def ttt_view(room):
    c = room.get("champ")
    if room["game"] != "tictactoe" and not (c is not None and c["game"] == "tictactoe"):
        return None
    started = room["phase"] in ("playing", "over") and room["t_round"] > 0
    return {
        "size": room["t_size"],
        "win": room["t_win"],
        "rounds": room["t_rounds"],
        "round": room["t_round"] if started else 0,
        "cells": list(room["t_cells"]) if started else None,
        "x": room["order"][(room["t_round"] - 1) % 2]["id"]
             if started and len(room["order"]) == 2 else None,
        "line": list(room["t_line"]) if room["t_line"] is not None else None,
        "last": room["t_last"],
        "draws": room["t_draws"],
        "pause": room["t_pause_since"] is not None,
    }


def clean_game(g):
    if g is None or g == "":
        return None
    if g in (TOURNAMENT, CHAMPIONSHIP):
        return g
    if g not in GAMES:
        raise GameError("Unknown game.")
    return g


# ---------------------------------------------------------------- tournaments
# The host queues up games; each is played in turn and players earn points
# by their place in it.

TOURNAMENT = "tournament"
TOUR_MAX_GAMES = 20


def tour_points(place, last_place):
    """1st-4th are fixed; from 5th down it's 2, except (joint) last gets 0."""
    fixed = {1: 10, 2: 7, 3: 5, 4: 2}
    if place in fixed:
        return fixed[place]
    return 0 if place == last_place else 2


def places_for(keys):
    """Competition ranking ("1, 1, 3"): 1 + how many have a strictly better
    (lower) key."""
    return [1 + sum(1 for o in keys if o < k) for k in keys]


def clean_tour_entry(raw):
    if not isinstance(raw, dict):
        raise GameError("Bad game in the queue.")
    game = raw.get("game")
    if not isinstance(game, str) or game not in GAMES:
        raise GameError("Unknown game in the queue.")
    eid = raw.get("id")
    e = {"id": eid if isinstance(eid, str) and 0 < len(eid) <= 12 else secrets.token_hex(3),
         "game": game, "n": 5, "word": "BINGO", "size": 3, "win": 3,
         "rounds": TTT_DEFAULT_ROUNDS, "turn_time": default_turn_time_for(game)}
    if game == "bingo":
        e["n"], e["word"] = clean_settings(raw.get("n", 5), raw.get("word"))
    elif game == "tictactoe":
        size = raw.get("size", 3)
        try:
            default_win = ttt_default_win(int(size))
        except (TypeError, ValueError):
            default_win = 3
        e["size"], e["win"], e["rounds"] = clean_ttt(
            size, raw.get("win", default_win), raw.get("rounds", TTT_DEFAULT_ROUNDS))
    if "turn_time" in raw:
        e["turn_time"] = clean_turn_time(raw["turn_time"])
    return e


def tour_entry_json(e):
    out = {"id": e["id"], "game": e["game"]}
    if e["game"] == "bingo":
        out.update(n=e["n"], word=e["word"])
    if e["game"] == "tictactoe":
        out.update(size=e["size"], win=e["win"], rounds=e["rounds"])
    out["turn_time"] = e["turn_time"]
    return out


def new_tour():
    return {"queue": [], "index": -1, "scored": -1, "done": False,
            "total": {}, "gained": {}, "place": {}, "saved": None}


def room_limit(room):
    """Highest "max players" the room's game allows. For a tournament, the
    smallest of the queued games' limits."""
    if room["champ"] is not None:
        return CHAMP_MAX_PLAYERS
    t = room["tour"]
    if t is None:
        return max_players_for(room["game"])
    return min([MAX_PLAYERS_LIMIT] + [max_players_for(e["game"]) for e in t["queue"]])


def tour_view(room):
    t = room["tour"]
    if t is None:
        return None
    running = t["index"] >= 0
    return {
        "queue": [tour_entry_json(e) for e in t["queue"]],
        "index": t["index"],
        "scored": t["scored"] == t["index"] and running,
        "done": t["done"],
        "standings": [
            {"id": q["id"], "name": q["name"], "left": q["left"],
             "total": t["total"][q["id"]], "gained": t["gained"].get(q["id"]),
             "place": t["place"].get(q["id"])}
            for q in room["players"] if q["id"] in t["total"]
        ] if running else [],
    }


def tour_start_game(room):
    """Put a queued game's settings on the room and start it."""
    t = room["tour"]
    e = t["queue"][t["index"]]
    room.update(game=e["game"], n=e["n"], word=e["word"], t_size=e["size"],
                t_win=e["win"], t_rounds=e["rounds"], turn_time=e["turn_time"])
    reset_game(room)
    start_game(room, active_players(room))


def tour_score(room):
    """Once a tournament game is over, add everyone's points for it."""
    t = room["tour"]
    if t is None or t["index"] < 0 or room["phase"] != "over":
        return
    # Everyone else left: nothing more to play.
    if len(active_players(room)) < 2:
        t["done"] = True
    if t["scored"] == t["index"]:
        return
    t["scored"] = t["index"]
    n = room["n"]
    in_game = [q for q in room["order"] if not q["left"]]
    # Finished players by their place; the rest (Bingo) by letters crossed.
    places = places_for([
        (q["rank"], 0) if q["rank"] is not None else
        (1 << 20, -min(count_lines(q["board"], room["calledset"], n), n) if q["board"] else 0)
        for q in in_game])
    last = max(places) if places else 0
    t["gained"].clear()
    t["place"].clear()
    for q, place in zip(in_game, places):
        pts = tour_points(place, last)
        t["place"][q["id"]] = place
        t["gained"][q["id"]] = pts
        t["total"][q["id"]] = t["total"].get(q["id"], 0) + pts
    if t["index"] >= len(t["queue"]) - 1 or len(active_players(room)) < 2:
        t["done"] = True


def view(room, me):
    """State as seen by `me`. Waiting players get the same shape with
    status "waiting", their queue position and no board."""
    # Old clients don't know "starting": they stay where the start came from.
    phase = (room["start_from"] if room["phase"] == "starting" and not handles_back(me)
             else room["phase"])
    playing = room["phase"] in ("playing", "over") and not champ_running(room)
    called = room["calledset"] if playing else set()
    n = room["n"]
    src = room["order"] if playing else room["players"]
    turning = (room["phase"] == "playing" and room["t_pause_since"] is None
               and bool(room["order"]))
    players = []
    for q in src:
        lines = count_lines(q["board"], called, n) if playing and q["board"] else 0
        players.append({
            "id": q["id"],
            "name": q["name"],
            "online": is_online(q),
            "left": q["left"],
            "letters": min(lines, n),
            "rank": q["rank"],
            "score": q["wins"],
            "back": q["back"],
        })
    return {
        "code": room["code"],
        "game": room["game"],
        "n": n,
        "word": room["word"],
        "max": room["max"],
        "max_limit": room_limit(room),
        "turn_time": room["turn_time"],
        "turn_left": round(max(0.0, room["turn_time"] - (now() - room["turn_since"])), 1)
                     if turning else None,
        "phase": phase,
        "start_left": round(max(0.0, room["start_at"] - now()), 1)
                      if phase == "starting" else None,
        "start_from": room["start_from"] if phase == "starting" else None,
        "back": me["back"],
        "me": me["id"],
        "host": room["host"],
        "players": players,
        "turn": room["order"][room["turn"]]["id"] if turning else None,
        "called": room["called"],
        "board": me["board"] if playing and not me["pending"] else None,
        "log": room["log"][-8:],
        "v": room["v"],
        "status": "waiting" if me["pending"] else "in",
        "buzz": me["buzz"],
        "buzz_from": me["buzz_from"],
        "queue": room["waiting"].index(me) + 1 if me["pending"] else None,
        "waiting": [{"id": w["id"], "name": w["name"], "online": is_online(w)}
                    for w in room["waiting"]],
        "ttt": ttt_view(room),
        "tour": tour_view(room),
        "champ": champ_view(room, me),
        **champ_game_views(room, me),
    }


# ---------------------------------------------------------------- championship
# One game, knockout bracket of 1v1 matches played at the same time. Each
# match runs as a hidden two-player room.

CHAMPIONSHIP = "championship"
CHAMP_MAX_PLAYERS = 8
CHAMP_COUNTDOWN = 15   # before a match starts (both can skip with Start now)
GUESS_TIME = 5         # seconds to enter a tie-break guess
GUESS_MAX = 1000
CHAMP_BUILD = 1        # first app build whose client can play a championship


def new_champ():
    return {"game": None, "matches": [], "rounds": 0, "done": False,
            "ended": False,  # the host ended it early
            "watching": {}}  # player id -> (match id, side)


def champ_running(room):
    c = room.get("champ")
    return c is not None and bool(c["matches"])


def new_match(mid, rnd, slot, third=False):
    return {"id": mid, "round": rnd, "slot": slot, "third": third,
            "a": None, "b": None, "a_known": False, "b_known": False,
            "state": "waiting",  # waiting | ready | playing | tiebreak | done
            "winner": None, "loser": None,
            "how": "",  # "" | bye | walkover | left | tiebreak
            "score": "", "dropped": False, "start_at": 0, "go": set(), "room": None,
            "tb_round": 0, "secret": 0, "tb_until": 0, "guesses": {}, "tb_last": None}


def m_has(m, pid):
    return (m["a_known"] and m["a"] == pid) or (m["b_known"] and m["b"] == pid)


def m_live(m):
    return m["state"] in ("playing", "tiebreak")


def champ_at(c, rnd, slot):
    for m in c["matches"]:
        if not m["third"] and m["round"] == rnd and m["slot"] == slot:
            return m
    return None


def champ_third(c):
    for m in c["matches"]:
        if m["third"]:
            return m
    return None


def match_of(c, pid):
    """The match a player is in (or waiting for), if any."""
    for m in c["matches"]:
        if m["state"] != "done" and m_has(m, pid):
            return m
    return None


def bye_order(pairs):
    """First-round pairs that get a bye, spread out (bit-reversed order)."""
    bits = pairs.bit_length() - 1
    return [int(format(i, f"0{bits}b")[::-1], 2) if bits else 0 for i in range(pairs)]


def by_id(room, pid):
    if pid is None:
        return None
    for q in room["players"]:
        if q["id"] == pid:
            return q
    return None


def champ_begin(room):
    """Seed a knockout bracket: random order, byes spread over the first
    round, a 3rd-place match from 4 players up."""
    c = room["champ"]
    players = active_players(room)[:]
    random.shuffle(players)
    k = len(players)
    size = 2
    while size < k:
        size *= 2
    c.update(rounds=size.bit_length() - 1, done=False, matches=[], watching={})
    mid = 0
    for r in range(c["rounds"]):
        for i in range(size >> (r + 1)):
            c["matches"].append(new_match(mid, r, i))
            mid += 1
    if k >= 4:
        c["matches"].append(new_match(mid, c["rounds"] - 1, 1, third=True))
    pairs = size // 2
    byes = set(bye_order(pairs)[:size - k])
    nxt = 0
    for i in range(pairs):
        m = champ_at(c, 0, i)
        m["a_known"] = m["b_known"] = True
        m["a"] = players[nxt]["id"]
        nxt += 1
        if i not in byes:
            m["b"] = players[nxt]["id"]
            nxt += 1
    for q in room["players"]:
        q["board"], q["rank"], q["wins"] = None, None, 0
    room.update(phase="playing", order=[], log=[])
    log(room, "Championship: " + ", ".join(q["name"] for q in players))
    champ_tick(room)


def champ_tick(room):
    """Move the championship along: play out matches, resolve tie-breaks,
    fill the next round, start matches whose countdown ran out."""
    c = room["champ"]
    if c["ended"]:
        return
    changed = True
    while changed:
        changed = False
        for m in c["matches"]:
            if m["state"] == "done":
                continue
            a, b = by_id(room, m["a"]), by_id(room, m["b"])
            gone_a = m["a_known"] and (a is None or a["left"])
            gone_b = m["b_known"] and (b is None or b["left"])
            if m_live(m) and (gone_a or gone_b):
                # Someone left mid-match: the other player goes through.
                champ_done(room, m, m["b"] if gone_a else m["a"], "left")
                changed = True
                continue
            if m["state"] != "waiting" and m["a_known"] and m["b_known"]:
                lost_a = a is not None and is_lost(a)
                lost_b = b is not None and is_lost(b)
                if lost_a and lost_b:
                    # Both lost connection: nobody goes through, so their next
                    # opponent wins by walkover.
                    log(room, f"{a['name']} and {b['name']} both lost connection")
                    champ_done(room, m, None, "dropped")
                    changed = True
                    continue
                if m["state"] == "tiebreak" and (lost_a or lost_b):
                    m["dropped"] = True
                    m["score"] = ""  # a level score isn't a result
                    champ_done(room, m, m["b"] if lost_a else m["a"], "")
                    changed = True
                    continue
            if m["state"] == "playing":
                g = m["room"]
                tick(g)
                if g["phase"] == "over":
                    champ_result(room, m)
                    changed = True
                continue
            if m["state"] == "tiebreak":
                if len(m["guesses"]) == 2 or now() >= m["tb_until"] + TURN_GRACE:
                    tie_break_resolve(room, m)
                    changed = True
                continue
            if not (m["a_known"] and m["b_known"]):
                continue
            if gone_a or gone_b:
                bye = m["round"] == 0 and not m["third"] and (m["a"] is None or m["b"] is None)
                champ_done(room, m, (None if gone_b else m["b"]) if gone_a else m["a"],
                           "bye" if bye else "walkover")
                changed = True
            elif m["state"] == "waiting":
                m["state"] = "ready"
                m["start_at"] = now() + CHAMP_COUNTDOWN
                changed = True
            elif m["state"] == "ready" and (now() >= m["start_at"]
                                            or (m["a"] in m["go"] and m["b"] in m["go"])):
                champ_play(room, m, a, b)
                changed = True
    f, t3 = champ_at(c, c["rounds"] - 1, 0), champ_third(c)
    if not c["done"] and f["state"] == "done" and (t3 is None or t3["state"] == "done"):
        c["done"] = True
        room["phase"] = "over"
        w = by_id(room, f["winner"])
        log(room, "Championship over" if w is None else f"{w['name']} is the champion!")
        touch(room)


def champ_play(room, m, a, b):
    g = {
        "code": f"{room['code']}:{m['id']}", "n": room["n"], "word": room["word"],
        "phase": "lobby", "host": room["host"], "players": [a, b], "order": [],
        "turn": 0, "turn_since": 0, "called": [], "calledset": set(), "log": [],
        "v": 0, "active": now(), "waiting": [], "denied": {}, "max": 2,
        "bonus_for": None, "turn_time": room["turn_time"], "game": room["champ"]["game"],
        "max_pref": 2, "start_kind": "game", "start_from": "lobby", "start_at": 0,
        "over_marked": False, "t_size": room["t_size"], "t_win": room["t_win"],
        "t_rounds": room["t_rounds"], "t_round": 0, "t_cells": [], "t_line": None,
        "t_last": None, "t_draws": 0, "t_pause_since": None, "forfeit": False, "tour": None,
        "champ": None, "is_match": True,
    }
    start_game(g, [a, b])
    m["room"] = g
    m["state"] = "playing"
    touch(room)


def winner_first(m):
    """The match score with the winner's wins first ("2–1"); m["score"] itself
    stays in bracket order (a–b), which is what the bracket shows."""
    parts = m["score"].split("–")
    if m["winner"] == m["b"] and len(parts) == 2:
        return f"{parts[1]}–{parts[0]}"
    return m["score"]


def champ_result(room, m):
    """A match's game just ended: a winner, or a tie-break if level."""
    a, b = by_id(room, m["a"]), by_id(room, m["b"])
    # A lost connection decides it; the rounds won so far aren't a result.
    m["dropped"] = room_forfeit = m["room"].get("forfeit", False)
    if m["room"]["game"] == "tictactoe" and not room_forfeit:
        m["score"] = f"{a['wins']}–{b['wins']}"
    if a["rank"] == b["rank"]:
        log(room, f"{a['name']} and {b['name']} are level - tie-break!")
        tie_break_start(m)
    else:
        w = a if (a["rank"] or 99) < (b["rank"] or 99) else b
        champ_done(room, m, w["id"], "")


def tie_break_start(m):
    m["state"] = "tiebreak"
    m["tb_round"] += 1
    m["secret"] = random.randint(1, GUESS_MAX)
    m["tb_until"] = now() + GUESS_TIME
    m["guesses"] = {}


def tie_break_resolve(room, m):
    """Closest guess wins; level (or nobody guessed) means another round.
    If only one player guessed in time, they win."""
    ga, gb = m["guesses"].get(m["a"]), m["guesses"].get(m["b"])
    m["tb_last"] = {"secret": m["secret"], "guesses": dict(m["guesses"])}
    w = None
    if ga is not None and gb is not None:
        da, db = abs(ga - m["secret"]), abs(gb - m["secret"])
        if da != db:
            w = m["a"] if da < db else m["b"]
    elif ga is not None:
        w = m["a"]
    elif gb is not None:
        w = m["b"]
    if w is None:
        tie_break_start(m)
    else:
        champ_done(room, m, w, "tiebreak")


def champ_done(room, m, winner, how):
    c = room["champ"]
    m["state"] = "done"
    m["how"] = how
    m["winner"] = winner
    m["loser"] = None if winner is None else (m["b"] if winner == m["a"] else m["a"])
    w, l = by_id(room, winner), by_id(room, m["loser"])
    if how in ("", "tiebreak", "left") and w is not None and l is not None:
        log(room, f"{w['name']} beat {l['name']}"
                  + (f" {winner_first(m)}" if m["score"] else "")
                  + (" on the tie-break" if how == "tiebreak" else "")
                  + (f" ({l['name']} left)" if how == "left" else "")
                  + (f" ({l['name']} lost connection)" if how == "" and m["dropped"] else ""))
    if m["third"]:
        return
    nxt = champ_at(c, m["round"] + 1, m["slot"] // 2)
    side = "a" if m["slot"] % 2 == 0 else "b"
    if nxt is not None:
        nxt[side] = winner
        nxt[side + "_known"] = True
    t3 = champ_third(c)
    if t3 is not None and m["round"] == c["rounds"] - 2:
        t3[side] = m["loser"]
        t3[side + "_known"] = True


def champ_leave(room, p):
    """A player left. If they had won their way into a match that hasn't
    started, the player they beat takes their place."""
    c = room["champ"]
    c["watching"].pop(p["id"], None)
    m = match_of(c, p["id"])
    if m is not None and not m["third"] and m["round"] > 0 and m["state"] in ("waiting", "ready"):
        side = 0 if (m["a_known"] and m["a"] == p["id"]) else 1
        f = champ_at(c, m["round"] - 1, m["slot"] * 2 + side)
        up = by_id(room, f["loser"]) if f is not None else None
        busy = match_of(c, up["id"]) if up is not None else None
        if (f is not None and f["winner"] == p["id"] and up is not None and not up["left"]
                and (busy is None or (busy["third"] and not m_live(busy)))):
            f["winner"], f["loser"] = up["id"], p["id"]
            m["a" if side == 0 else "b"] = up["id"]
            m["state"] = "waiting"
            if busy is not None:
                # They were heading for the 3rd-place match: that slot is empty now.
                if busy["a"] == up["id"]:
                    busy["a"] = None
                if busy["b"] == up["id"]:
                    busy["b"] = None
                busy["state"] = "waiting"
            log(room, f"{up['name']} takes {p['name']}'s place")
    champ_tick(room)


def champ_room_for(room, p, buzz):
    """The match room a move or buzz goes to."""
    c = room["champ"]
    m = match_of(c, p["id"])
    if m is not None and m["state"] == "playing":
        return m["room"]
    if buzz:
        w = c["watching"].get(p["id"])
        if w is not None:
            wm = c["matches"][w[0]]
            if wm["state"] == "playing":
                return wm["room"]
    raise GameError("You're not in a match right now.")


def act_guess(room, p, d):
    """Tie-break guess (1-1000)."""
    c = room["champ"]
    m = match_of(c, p["id"]) if c is not None else None
    if m is None or m["state"] != "tiebreak" or room["phase"] != "playing":
        raise GameError("There is no tie-break right now.")
    try:
        g = int(d.get("guess"))
    except (TypeError, ValueError):
        g = None
    if g is None or not 1 <= g <= GUESS_MAX:
        raise GameError(f"Guess a number from 1 to {GUESS_MAX}.")
    if p["id"] in m["guesses"]:
        raise GameError("You already guessed.")
    m["guesses"][p["id"]] = g
    champ_tick(room)


def act_go(room, p, d):
    """Start now: the match begins as soon as both its players tapped it."""
    c = room["champ"]
    m = match_of(c, p["id"]) if c is not None else None
    if m is None or m["state"] != "ready" or room["phase"] != "playing":
        raise GameError("Your match isn't about to start.")
    m["go"].add(p["id"])
    champ_tick(room)


def act_watch(room, p, d):
    """Spectate a match (None to stop). `side` picks whose bingo board to show."""
    c = room["champ"]
    if c is None or not c["matches"] or room["phase"] != "playing":
        raise GameError("No championship running.")
    raw = d.get("match")
    if raw is None:
        c["watching"].pop(p["id"], None)
        return
    try:
        mid = int(raw)
    except (TypeError, ValueError):
        raise GameError("No such match.")
    if not 0 <= mid < len(c["matches"]):
        raise GameError("No such match.")
    m = c["matches"][mid]
    if m_has(m, p["id"]):
        raise GameError("That's your own match.")
    if m["state"] not in ("playing", "tiebreak"):
        raise GameError("That match isn't being played.")
    side = d.get("side") if isinstance(d.get("side"), str) else None
    c["watching"][p["id"]] = (mid, m["b"] if side == m["b"] else m["a"])


def champ_view(room, me):
    c = room["champ"]
    if c is None:
        return None

    def tb(m):
        return {
            "round": m["tb_round"],
            "left": round(max(0.0, m["tb_until"] - now()), 1),
            "guessed": [pid for pid in (m["a"], m["b"]) if pid in m["guesses"]],
            "mine": m["guesses"].get(me["id"]),
            "last": m["tb_last"],
        }

    mine = match_of(c, me["id"])
    w = c["watching"].get(me["id"])
    return {
        "game": c["game"],
        "rounds": c["rounds"],
        "done": c["done"],
        "ended": c["ended"],
        "mine": mine["id"] if mine else None,
        "watching": w[0] if w else None,
        "watch_side": w[1] if w else None,
        "matches": [{
            "id": m["id"], "round": m["round"], "slot": m["slot"], "third": m["third"],
            "a": m["a"], "b": m["b"], "a_known": m["a_known"], "b_known": m["b_known"],
            "state": m["state"], "winner": m["winner"], "loser": m["loser"],
            "how": m["how"], "score": m["score"],
            "start_left": round(max(0.0, m["start_at"] - now()), 1)
                          if m["state"] == "ready" else None,
            "go": sorted(m["go"]) if m["state"] == "ready" else [],
            "tb": tb(m) if m["state"] == "tiebreak" or m["tb_last"] is not None else None,
        } for m in c["matches"]],
    }


def champ_game_views(room, me):
    """The game views a championship player needs: their own match, and the
    match they're watching (seen from one of its players)."""
    c = room["champ"]
    if c is None or not c["matches"] or room["phase"] != "playing":
        return {}
    out = {}
    mine = match_of(c, me["id"])
    if mine is not None and mine["state"] == "playing":
        out["match"] = view(mine["room"], me)
    w = c["watching"].get(me["id"])
    if w is not None:
        m = c["matches"][w[0]]
        side = by_id(room, w[1])
        if m["room"] is not None and side is not None and m["state"] != "done":
            out["watch"] = {**view(m["room"], side), "spectating": True}
    return out


# ---------------------------------------------------------------- API actions

def api_create(d):
    name = clean_name(d.get("name"))
    n, word = clean_settings(d.get("n", 5), d.get("word"))
    game = clean_game(d.get("game"))
    max_players = clean_max(d.get("max", recommended_max_for(game)), 0, max_players_for(game))
    turn_time = clean_turn_time(d.get("turn_time", default_turn_time_for(game)))
    code = new_code()
    p = new_player(name)
    note_build(p, d.get("build"))
    ROOMS[code] = {
        "code": code, "n": n, "word": word, "phase": "lobby", "host": p["id"],
        "players": [p], "order": [], "turn": 0, "turn_since": 0,
        "called": [], "calledset": set(), "log": [], "v": 0, "active": now(),
        "waiting": [], "denied": {}, "max": max_players,
        "bonus_for": None,  # turn_since of the turn that already got buzz time
        "turn_time": turn_time,
        "game": game,  # None until the host picks one in the lobby
        "max_pref": max_players,  # host's chosen max, restored when switching games
        # while "starting": what to start, where from, and when at the latest
        "start_kind": "game", "start_from": "lobby", "start_at": 0,
        "over_marked": False,  # players' "back" flags were reset for this game
        # tic-tac-toe
        "t_size": 3, "t_win": 3, "t_rounds": TTT_DEFAULT_ROUNDS,
        "t_round": 0, "t_cells": [], "t_line": None, "t_last": None,
        "t_draws": 0, "t_pause_since": None, "forfeit": False,
        "tour": None,  # set while the room's game is a tournament
        "champ": None,  # set while the room's game is a championship
        "is_match": False,  # a championship match, not a real room
    }
    return {"code": code, "token": p["token"]}


def api_join(d):
    """Ask to join. The player waits until the host accepts (act_accept)."""
    room = get_room(d.get("code"))
    name = clean_name(d.get("name"))
    purge_waiting(room)
    taken = active_players(room) + room["waiting"]
    if any(p["name"].lower() == name.lower() for p in taken):
        raise GameError("Someone in the room already has that name.")
    if len(active_players(room)) >= room["max"]:
        raise GameError("Room is full.")
    if len(room["waiting"]) >= MAX_WAITING:
        raise GameError("Too many people are waiting. Try again later.")
    p = new_player(name)
    note_build(p, d.get("build"))
    p["pending"] = True
    room["waiting"].append(p)
    touch(room)
    return {"code": room["code"], "token": p["token"]}


def api_state(code, token, build=None):
    room = get_room(code)
    p = get_player(room, token)
    p["seen"] = now()
    room["active"] = p["seen"]  # someone is still checking in, so the room isn't idle
    note_build(p, build)
    purge_waiting(room)
    tick(room)
    after_update(room)
    return view(room, p)


def act_settings(room, p, d):
    require_host(room, p)
    if room["phase"] != "lobby":
        raise GameError("Settings can only change in the lobby.")
    # Each group is optional: clients send the settings of the chosen game.
    bingo = clean_settings(d.get("n"), d.get("word")) if "n" in d or "word" in d else None
    ttt = clean_ttt(d.get("size", room["t_size"]), d.get("win", room["t_win"]),
                    d.get("rounds", room["t_rounds"])) \
        if "size" in d or "win" in d or "rounds" in d else None
    max_players = clean_max(d.get("max"), len(active_players(room)),
                            room_limit(room)) if "max" in d else None
    turn_time = clean_turn_time(d.get("turn_time")) if "turn_time" in d else None
    if bingo is not None:
        room["n"], room["word"] = bingo
    if ttt is not None:
        room["t_size"], room["t_win"], room["t_rounds"] = ttt
    if max_players is not None and max_players != room["max"]:
        room["max"] = room["max_pref"] = max_players
    if turn_time is not None:
        room["turn_time"] = turn_time


def act_game(room, p, d):
    """Host picks which game the room plays (lobby only)."""
    require_host(room, p)
    if room["phase"] != "lobby":
        raise GameError("The game can only change in the lobby.")
    game = clean_game(d.get("game"))
    if game == TOURNAMENT:
        if room["tour"] is None:
            room["tour"] = new_tour()
        room["champ"] = None
        room["game"] = game
        room["max"] = min(room["max_pref"], room_limit(room))
        return
    if game == CHAMPIONSHIP:
        k = len(active_players(room))
        if k > CHAMP_MAX_PLAYERS:
            raise GameError(f"A championship is for up to {CHAMP_MAX_PLAYERS} players. "
                            f"There are {k} in the room.")
        if room["champ"] is None:
            room["champ"] = new_champ()
        room["tour"] = None
        room["game"] = game
        room["max"] = min(room["max_pref"], CHAMP_MAX_PLAYERS)
        return
    limit, k = max_players_for(game), len(active_players(room))
    if k > limit:
        raise GameError(f"{GAME_NAMES.get(game)} is for up to {limit} players. There are {k} in the room.")
    # Switch to the new game's default turn time, unless the host changed it.
    if room["turn_time"] == default_turn_time_for(room["game"]):
        room["turn_time"] = default_turn_time_for(game)
    room["tour"] = None
    room["champ"] = None
    room["game"] = game
    room["max"] = min(room["max_pref"], limit)


def act_champ(room, p, d):
    """Host picks the game every championship match plays (lobby only)."""
    require_host(room, p)
    c = room["champ"]
    if c is None:
        raise GameError("Choose Championship first.")
    if room["phase"] != "lobby":
        raise GameError("The game can only change in the lobby.")
    game = d.get("game")
    if not isinstance(game, str) or game not in GAMES:
        raise GameError("Unknown game.")
    if room["turn_time"] == default_turn_time_for(c["game"]):
        room["turn_time"] = default_turn_time_for(game)
    c["game"] = game


def act_tour(room, p, d):
    """Host replaces the tournament's queue of games (lobby only)."""
    require_host(room, p)
    t = room["tour"]
    if t is None:
        raise GameError("Choose Tournament first.")
    if room["phase"] != "lobby":
        raise GameError("The games can only change in the lobby.")
    raw = d.get("queue")
    if not isinstance(raw, list):
        raise GameError("Bad queue.")
    if len(raw) > TOUR_MAX_GAMES:
        raise GameError(f"A tournament can have up to {TOUR_MAX_GAMES} games.")
    queue = [clean_tour_entry(e) for e in raw]
    k = len(active_players(room))
    for e in queue:
        limit = max_players_for(e["game"])
        if k > limit:
            raise GameError(f"{GAME_NAMES[e['game']]} is for up to {limit} players. "
                            f"There are {k} in the room.")
    seen = set()
    for e in queue:
        if e["id"] in seen:
            e["id"] = secrets.token_hex(3)
        seen.add(e["id"])
    t["queue"] = queue
    room["max"] = min(room["max_pref"], room_limit(room))


def act_next(room, p, d):
    """Host starts the next game of the tournament."""
    require_host(room, p)
    t = room["tour"]
    if t is None or t["index"] < 0:
        raise GameError("No tournament is running.")
    if room["phase"] != "over":
        raise GameError("The game is still running.")
    if t["done"]:
        raise GameError("The tournament is over.")
    if len(active_players(room)) < 2:
        t["done"] = True
        return
    launch(room, p, "next", "over")


def act_ready(room, p, d):
    """"Go now": I'm ready for the game the host just started."""
    p["back"] = True


def act_start(room, p, d):
    require_host(room, p)
    if room["phase"] != "lobby":
        raise GameError("Game already started.")
    if room["game"] is None:
        raise GameError("Choose a game first.")
    players = [q for q in room["players"] if not q["left"]]
    if len(players) < MIN_PLAYERS:
        raise GameError(f"Need at least {MIN_PLAYERS} players.")
    c = room["champ"]
    if c is not None:
        if c["game"] is None:
            raise GameError("Choose the championship's game.")
        if len(players) > CHAMP_MAX_PLAYERS:
            raise GameError(f"A championship is for up to {CHAMP_MAX_PLAYERS} players.")
        for q in players:
            if q["build"] < CHAMP_BUILD:
                raise GameError(f"{q['name']} needs to update the app to play Championship.")
        launch(room, p, "champ", "lobby")
        return
    t = room["tour"]
    if t is not None:
        if not t["queue"]:
            raise GameError("Add a game first.")
        for e in t["queue"]:
            if len(players) > max_players_for(e["game"]):
                raise GameError(f"{GAME_NAMES[e['game']]} is for up to "
                                f"{max_players_for(e['game'])} players.")
        launch(room, p, "tour", "lobby")
        return
    if len(players) > max_players_for(room["game"]):
        raise GameError(f"{GAME_NAMES.get(room['game'])} is for up to "
                        f"{max_players_for(room['game'])} players.")
    launch(room, p, "game", "lobby")


def launch(room, p, kind, frm):
    """Start right away if everyone is back in the room; otherwise give the
    others START_COUNTDOWN seconds (or until they all tap "Go now")."""
    p["back"] = True
    room["start_kind"], room["start_from"] = kind, frm
    if all(q["back"] for q in active_players(room)):
        begin(room)
    else:
        room["phase"] = "starting"
        room["start_at"] = now() + START_COUNTDOWN


def start_if_due(room):
    if room["phase"] != "starting":
        return
    if now() >= room["start_at"] or all(q["back"] for q in active_players(room)):
        begin(room)
        touch(room)


def begin(room):
    t = room["tour"]
    if len(active_players(room)) < MIN_PLAYERS:
        # Everyone else left during the countdown.
        room["phase"] = room["start_from"]
        if room["start_from"] == "over" and t is not None:
            t["done"] = True
        return
    for q in room["players"]:
        q["back"] = True
    if room["start_kind"] == "champ" and room["champ"] is not None:
        champ_begin(room)
    elif room["start_kind"] == "next" and t is not None:
        t["index"] += 1
        tour_start_game(room)
    elif room["start_kind"] == "tour" and t is not None:
        tour_begin(room)
    else:
        start_game(room, active_players(room))


def tour_begin(room):
    t = room["tour"]
    t.update(index=0, scored=-1, done=False,
             saved=(room["n"], room["word"], room["t_size"], room["t_win"],
                    room["t_rounds"], room["turn_time"]))
    t["total"] = {q["id"]: 0 for q in active_players(room)}
    t["gained"], t["place"] = {}, {}
    tour_start_game(room)


def start_game(room, players):
    if room["game"] == "tictactoe":
        for q in players:
            q["board"], q["rank"], q["wins"] = None, None, 0
        order = players[:]
        random.shuffle(order)
        room.update(order=order, called=[], calledset=set(), phase="playing", log=[], t_draws=0)
        ttt_start_round(room, 1)
        return
    n = room["n"]
    for q in players:
        board = list(range(1, n * n + 1))
        random.shuffle(board)
        q["board"], q["rank"] = board, None
    order = players[:]
    random.shuffle(order)
    room.update(order=order, turn=0, turn_since=now(), called=[], calledset=set(),
                phase="playing", log=[])
    log(room, "Turn order: " + " → ".join(q["name"] for q in order))


def act_call(room, p, d):
    if room["phase"] != "playing" or room["game"] != "bingo":
        raise GameError("The game is not running.")
    if room["order"][room["turn"]] is not p:
        raise GameError("It's not your turn.")
    n = room["n"]
    try:
        num = int(d.get("num"))
    except (TypeError, ValueError):
        raise GameError("Pick a number.")
    if not 1 <= num <= n * n:
        raise GameError("Number out of range.")
    if num in room["calledset"]:
        raise GameError(f"{num} was already called.")
    call_number(room, p, num)


def call_number(room, p, num, auto=False):
    n = room["n"]
    room["called"].append(num)
    room["calledset"].add(num)
    log(room, f"Time's up - {num} picked for {p['name']}" if auto else f"{p['name']} called {num}")

    newly = [q for q in room["order"]
             if q["rank"] is None and not q["left"]
             and count_lines(q["board"], room["calledset"], n) >= n]
    if newly:
        rank = sum(1 for q in room["order"] if q["rank"] is not None) + 1
        for q in newly:
            q["rank"] = rank  # simultaneous finishers share the place
        names = ", ".join(q["name"] for q in newly)
        log(room, f"{names} got {room['word']}! (place {rank})")
    maybe_end_or_advance(room)


def act_place(room, p, d):
    """Tic-tac-toe move: put my mark in a cell."""
    if room["phase"] != "playing" or room["game"] != "tictactoe":
        raise GameError("The game is not running.")
    if room["t_pause_since"] is not None:
        raise GameError("The next round is about to start.")
    if room["order"][room["turn"]] is not p:
        raise GameError("It's not your turn.")
    try:
        cell = int(d.get("cell"))
    except (TypeError, ValueError):
        raise GameError("Pick a cell.")
    if not 0 <= cell < len(room["t_cells"]):
        raise GameError("Cell out of range.")
    if room["t_cells"][cell] is not None:
        raise GameError("That cell is taken.")
    ttt_place(room, p, cell)


def act_buzz(room, p, d):
    """"Teacher's coming!": vibrate the current player's phone to hurry them."""
    if room["phase"] != "playing":
        raise GameError("The game is not running.")
    if room["t_pause_since"] is not None:
        raise GameError("The next round is about to start.")
    target = room["order"][room["turn"]]
    if target is p:
        raise GameError("It's your turn - you can't buzz yourself.")
    if now() - p["buzzed_at"] < BUZZ_COOLDOWN:
        raise GameError("Easy! Wait a moment before buzzing again.")
    p["buzzed_at"] = now()
    target["buzz"] += 1
    target["buzz_from"] = p["name"]
    # The first buzz of a turn gives the player extra time, but never more
    # than the host's turn time in total (so turns can't be stretched forever).
    bonus = 0
    if room["bonus_for"] != room["turn_since"]:
        bonus = min(BUZZ_BONUS, max(0.0, now() - room["turn_since"]))
        room["turn_since"] += bonus
        room["bonus_for"] = room["turn_since"]
    extra = f" (+{int(bonus)}s)" if bonus >= 1 else ""
    log(room, f"{p['name']} buzzed {target['name']} - teacher's coming!{extra}")


def act_accept(room, p, d):
    require_host(room, p)
    w = find_waiting(room, d.get("id"))
    if room["phase"] != "lobby":
        raise GameError("You can let people in after the tournament."
                        if room["tour"] is not None else
                        "You can let people in once this game ends.")
    if len(active_players(room)) >= room["max"]:
        raise GameError("Room is full.")
    room["waiting"].remove(w)
    w["pending"] = False
    room["players"].append(w)


def act_reject(room, p, d):
    require_host(room, p)
    w = find_waiting(room, d.get("id"))
    room["waiting"].remove(w)
    room["denied"][w["token"]] = "The host declined your request."
    while len(room["denied"]) > 50:
        del room["denied"][next(iter(room["denied"]))]


def act_leave(room, p, d):
    if p["pending"]:            # cancelling a join request
        room["waiting"].remove(p)
        touch(room)
        return "gone"
    if room["phase"] == "lobby" or (room["phase"] == "starting" and room["start_from"] == "lobby"):
        room["players"].remove(p)
    else:
        p["left"] = True
        log(room, f"{p['name']} left")
    remaining = [q for q in room["players"] if not q["left"]]
    if not remaining:
        del ROOMS[room["code"]]
        return "gone"
    if room["host"] == p["id"]:
        room["host"] = remaining[0]["id"]
        log(room, f"{remaining[0]['name']} is now the host")
    if champ_running(room):
        if room["phase"] == "playing":
            champ_leave(room, p)
        return
    if room["phase"] == "playing":
        if len(competing(room)) <= 1:
            finish_game(room)
        elif room["order"][room["turn"]] is p:
            advance_turn(room)


def act_restart(room, p, d):
    """"Back to room": anyone can take the room back to the lobby once a game is over.
    Only the player who taps it goes back: the others keep seeing their results
    until they tap it too."""
    if room["phase"] in ("lobby", "starting"):
        p["back"] = True
        return
    c = room["champ"]
    if c is not None and c["matches"] and room["phase"] == "playing":
        # Ending a championship early: everyone sees it stop (bracket as it
        # was), then each player goes back to the room in their own time.
        require_host(room, p)
        log(room, f"{p['name']} ended the championship")
        room["phase"] = "over"
        c["ended"] = True
        c["watching"] = {}
        return
    if room["phase"] != "over":
        raise GameError("The game is still running.")
    if c is not None:
        c.update(matches=[], rounds=0, done=False, ended=False, watching={})
    t = room["tour"]
    if t is not None and t["index"] >= 0:
        if not t["done"]:
            require_host(room, p)  # ending a tournament early
        n, word, size, win, rounds, turn_time = t["saved"]
        room.update(game=TOURNAMENT, n=n, word=word, t_size=size, t_win=win,
                    t_rounds=rounds, turn_time=turn_time)
        t.update(index=-1, scored=-1, done=False, total={}, gained={}, place={})
    room["players"] = [q for q in room["players"] if not q["left"]]
    reset_game(room)
    room["phase"] = "lobby"
    room["max"] = min(room["max_pref"], room_limit(room))
    p["back"] = True


def after_update(room):
    """After anything that can change the phase: score tournament games and
    mark everyone as "still on the results" when a game has just ended."""
    start_if_due(room)  # e.g. the last player just tapped "Go now"
    if room["phase"] == "over" and not room["over_marked"]:
        room["over_marked"] = True
        for q in room["players"]:
            q["back"] = not handles_back(q)  # old clients never tap "Back to room"
    elif room["phase"] != "over":
        room["over_marked"] = False
    tour_score(room)


def reset_game(room):
    """Clear the last game's boards, ranks and log."""
    for q in room["players"]:
        q["board"], q["rank"], q["wins"] = None, None, 0
    room.update(order=[], turn=0, called=[], calledset=set(), log=[],
                t_round=0, t_cells=[], t_line=None, t_last=None, t_draws=0, t_pause_since=None,
                forfeit=False)


ACTIONS = {
    "/api/settings": act_settings,
    "/api/game": act_game,
    "/api/start": act_start,
    "/api/call": act_call,
    "/api/place": act_place,
    "/api/leave": act_leave,
    "/api/restart": act_restart,
    "/api/accept": act_accept,
    "/api/reject": act_reject,
    "/api/buzz": act_buzz,
    "/api/tour": act_tour,
    "/api/next": act_next,
    "/api/ready": act_ready,
    "/api/champ": act_champ,
    "/api/guess": act_guess,
    "/api/go": act_go,
    "/api/watch": act_watch,
}


def run_action(path, d):
    if path == "/api/create":
        return api_create(d)
    if path == "/api/join":
        return api_join(d)
    fn = ACTIONS.get(path)
    if not fn:
        raise GameError("Unknown endpoint.", 404)
    room = get_room(d.get("code"))
    p = get_player(room, d.get("token"))
    p["seen"] = now()
    note_build(p, d.get("build"))
    if p["pending"] and fn is not act_leave:
        raise GameError("Wait for the host to let you in.", 403)
    purge_waiting(room)
    tick(room)
    after_update(room)
    # In a championship, moves and buzzes go to a match's own room.
    if (champ_running(room) and room["phase"] == "playing"
            and fn in (act_call, act_place, act_buzz)):
        fn(champ_room_for(room, p, fn is act_buzz), p, d)
        champ_tick(room)
        touch(room)
        return view(room, p)
    if fn(room, p, d) == "gone":
        return {"gone": True}
    after_update(room)
    touch(room)
    return view(room, p) if not p["left"] else {"gone": True}


# ---------------------------------------------------------------- HTTP

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send_body(self, status, body, ctype):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, status, obj):
        self.send_body(status, json.dumps(obj).encode(), "application/json")

    def api(self, fn):
        try:
            with LOCK:
                result = fn()
            self.send_json(200, result)
        except GameError as e:
            self.send_json(e.status, {"error": str(e)})
        except Exception:
            traceback.print_exc()
            self.send_json(500, {"error": "Server error."})

    def do_GET(self):
        u = urlparse(self.path)
        if u.path in ("/", "/index.html"):
            try:
                with open(INDEX, "rb") as f:
                    body = f.read()
            except OSError:
                return self.send_body(500, b"index.html missing next to server.py", "text/plain")
            return self.send_body(200, body, "text/html; charset=utf-8")
        if u.path == "/api/state":
            q = parse_qs(u.query)
            return self.api(lambda: api_state(q.get("code", [""])[0], q.get("token", [""])[0],
                                              q.get("build", [None])[0]))
        self.send_body(404, b"Not found", "text/plain")

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length > 10_000:
            return self.send_json(413, {"error": "Too large."})
        try:
            data = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(data, dict):
                raise ValueError
        except ValueError:
            return self.send_json(400, {"error": "Bad JSON."})
        path = urlparse(self.path).path
        self.api(lambda: run_action(path, data))


def lan_ips():
    ips = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ips.add(info[4][0])
    except OSError:
        pass
    for target in ("8.8.8.8", "192.168.43.255", "10.255.255.255"):
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect((target, 80))
            ips.add(s.getsockname()[0])
            s.close()
        except OSError:
            pass
    return sorted(ip for ip in ips if not ip.startswith("127.") and ip != "0.0.0.0")


def main():
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.daemon_threads = True
    print(f"\n  Backbench server running on port {PORT}")
    print(f"  On this phone:   http://localhost:{PORT}")
    ips = lan_ips()
    for ip in ips:
        print(f"  For friends:     http://{ip}:{PORT}")
    if not ips:
        print("  Couldn't detect your hotspot IP. Run `ifconfig` and look for")
        print("  the wlan/ap/swlan interface address (often 192.168.x.1).")
    print("\n  Ctrl+C to stop.\n")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
