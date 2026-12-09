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

def clean_name(name):
    name = " ".join(str(name or "").split())[:16]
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
    }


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
    lost = [p for p in c if not is_online(p) and now() - p["seen"] >= OFFLINE_AFTER + OFFLINE_GRACE]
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
    log(room, f"{loser['name']} lost connection - {winner['name']} wins")
    log(room, "Game over!")
    touch(room)


def tick(room):
    """Time-based game rules; run on every request since there's no timer thread."""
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
    if room["game"] != "tictactoe":
        return None
    started = room["phase"] != "lobby" and room["t_round"] > 0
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
    if g not in GAMES:
        raise GameError("Unknown game.")
    return g


def view(room, me):
    """State as seen by `me`. Waiting players get the same shape with
    status "waiting", their queue position and no board."""
    playing = room["phase"] != "lobby"
    called = room["calledset"] if playing else set()
    n = room["n"]
    src = room["order"] if playing else room["players"]
    turning = room["phase"] == "playing" and room["t_pause_since"] is None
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
        })
    return {
        "code": room["code"],
        "game": room["game"],
        "n": n,
        "word": room["word"],
        "max": room["max"],
        "max_limit": max_players_for(room["game"]),
        "turn_time": room["turn_time"],
        "turn_left": round(max(0.0, room["turn_time"] - (now() - room["turn_since"])), 1)
                     if turning else None,
        "phase": room["phase"],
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
    }


# ---------------------------------------------------------------- API actions

def api_create(d):
    name = clean_name(d.get("name"))
    n, word = clean_settings(d.get("n", 5), d.get("word"))
    game = clean_game(d.get("game"))
    max_players = clean_max(d.get("max", recommended_max_for(game)), 0, max_players_for(game))
    turn_time = clean_turn_time(d.get("turn_time", default_turn_time_for(game)))
    code = new_code()
    p = new_player(name)
    ROOMS[code] = {
        "code": code, "n": n, "word": word, "phase": "lobby", "host": p["id"],
        "players": [p], "order": [], "turn": 0, "turn_since": 0,
        "called": [], "calledset": set(), "log": [], "v": 0, "active": now(),
        "waiting": [], "denied": {}, "max": max_players,
        "bonus_for": None,  # turn_since of the turn that already got buzz time
        "turn_time": turn_time,
        "game": game,  # None until the host picks one in the lobby
        "max_pref": max_players,  # host's chosen max, restored when switching games
        # tic-tac-toe
        "t_size": 3, "t_win": 3, "t_rounds": TTT_DEFAULT_ROUNDS,
        "t_round": 0, "t_cells": [], "t_line": None, "t_last": None,
        "t_draws": 0, "t_pause_since": None,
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
    p["pending"] = True
    room["waiting"].append(p)
    touch(room)
    return {"code": room["code"], "token": p["token"]}


def api_state(code, token):
    room = get_room(code)
    p = get_player(room, token)
    p["seen"] = now()
    purge_waiting(room)
    tick(room)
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
                            max_players_for(room["game"])) if "max" in d else None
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
    limit, k = max_players_for(game), len(active_players(room))
    if k > limit:
        raise GameError(f"{GAME_NAMES.get(game)} is for up to {limit} players. There are {k} in the room.")
    # Switch to the new game's default turn time, unless the host changed it.
    if room["turn_time"] == default_turn_time_for(room["game"]):
        room["turn_time"] = default_turn_time_for(game)
    room["game"] = game
    room["max"] = min(room["max_pref"], limit)


def act_start(room, p, d):
    require_host(room, p)
    if room["phase"] != "lobby":
        raise GameError("Game already started.")
    if room["game"] is None:
        raise GameError("Choose a game first.")
    players = [q for q in room["players"] if not q["left"]]
    if len(players) < MIN_PLAYERS:
        raise GameError(f"Need at least {MIN_PLAYERS} players.")
    if len(players) > max_players_for(room["game"]):
        raise GameError(f"{GAME_NAMES.get(room['game'])} is for up to "
                        f"{max_players_for(room['game'])} players.")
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
        raise GameError("You can let people in once this game ends.")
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
    if room["phase"] == "lobby":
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
    if room["phase"] == "playing":
        if len(competing(room)) <= 1:
            finish_game(room)
        elif room["order"][room["turn"]] is p:
            advance_turn(room)


def act_restart(room, p, d):
    """"Back to room": anyone can take the room back to the lobby once a game is over."""
    if room["phase"] != "over":
        raise GameError("The game is still running.")
    room["players"] = [q for q in room["players"] if not q["left"]]
    for q in room["players"]:
        q["board"], q["rank"], q["wins"] = None, None, 0
    room.update(phase="lobby", order=[], turn=0, called=[], calledset=set(), log=[],
                t_round=0, t_cells=[], t_line=None, t_last=None, t_draws=0, t_pause_since=None)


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
    if p["pending"] and fn is not act_leave:
        raise GameError("Wait for the host to let you in.", 403)
    purge_waiting(room)
    tick(room)
    if fn(room, p, d) == "gone":
        return {"gone": True}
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
            return self.api(lambda: api_state(q.get("code", [""])[0], q.get("token", [""])[0]))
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
