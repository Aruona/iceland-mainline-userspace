#!/usr/bin/env python3
"""On-device D-Bus Claim/Release stress; needs Python GI only for testing."""
import argparse
import collections
import sys
from gi.repository import Gio, GLib

parser = argparse.ArgumentParser()
parser.add_argument("--rounds", type=int, default=100)
args = parser.parse_args()
address = Gio.dbus_address_get_for_bus_sync(Gio.BusType.SYSTEM, None)
flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
clients = [Gio.DBusConnection.new_for_address_sync(address, flags, None, None) for _ in range(4)]
name = "net.hadess.SensorProxy"
path = "/net/hadess/SensorProxy"
loop = GLib.MainLoop()
errors = collections.Counter()
state = dict(round=0, pending=0, replies=0, timed_out=False)


def owner():
    return clients[0].call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus",
                               "org.freedesktop.DBus", "GetNameOwner",
                               GLib.Variant("(s)", (name,)), None,
                               Gio.DBusCallFlags.NONE, 5000, None).unpack()[0]


original_owner = owner()


def done(connection, result, _):
    try:
        connection.call_finish(result)
    except GLib.Error as error:
        errors[Gio.DBusError.get_remote_error(error) or str(error)] += 1
    state["pending"] -= 1
    state["replies"] += 1
    if not state["pending"]:
        GLib.idle_add(batch)


def batch():
    if state["round"] >= args.rounds:
        loop.quit()
        return GLib.SOURCE_REMOVE
    state["round"] += 1
    calls = [(client, action + sensor) for client in clients
             for sensor in ("Light", "Accelerometer")
             for action in ("Claim", "Release", "Claim", "Release")]
    state["pending"] = len(calls)
    for client, method in calls:
        client.call(name, path, name, method, None, None, Gio.DBusCallFlags.NONE,
                    5000, None, done, None)
    return GLib.SOURCE_REMOVE


def timeout():
    state["timed_out"] = True
    loop.quit()
    return GLib.SOURCE_REMOVE


GLib.idle_add(batch)
GLib.timeout_add_seconds(120, timeout)
loop.run()
same_owner = owner() == original_owner
for client in clients:
    client.close_sync(None)
print(dict(state, errors=dict(errors), same_owner=same_owner))
bad_errors = set(errors) - {"net.hadess.SensorProxy.Error.Cancelled"}
sys.exit(bool(state["timed_out"] or bad_errors or not same_owner))
