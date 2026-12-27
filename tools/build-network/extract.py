#!/usr/bin/env python3
"""Pull the walkable network out of an OpenStreetMap extract.

Reads NewYork.osm.gz from BBBike (OSM XML, gzipped) and writes two JSONL
files: the walkable ways with their geometry, and nothing else. Everything
after this — the graph, the blocks, the binary the app bundles — is done by
the Swift tool next door, which can be read by anyone checking the rules.

Data (c) OpenStreetMap contributors, ODbL 1.0.
https://www.openstreetmap.org/copyright

Two passes, because OSM XML puts nodes before ways and a way is a list of
node ids. Pass one keeps the ways worth having and remembers which node ids
they need; pass two reads the coordinates back. The alternative — holding
every node in the extract — is twenty million of them for a city with about
two million walkable ones.
"""

import gzip
import json
import sys
import xml.parsers.expat
from array import array

# What counts as walkable.
#
# Sidewalks in New York are their own ways, imported from the city's own
# data, so most of what comes back is `footway`. That is a gift: a trace on
# the sidewalk snaps to the sidewalk rather than to the middle of the road.
# Roads are kept too, because not every street has its sidewalks mapped and
# because a road is what a bridge usually is.
WALKABLE = {
    # Ways that are for walking.
    "footway", "path", "pedestrian", "steps", "living_street",
    "track", "corridor", "cycleway", "bridleway",
    # Roads you can walk along.
    "residential", "unclassified", "service", "tertiary", "tertiary_link",
    "secondary", "secondary_link", "primary", "primary_link",
    "road", "busway",
}
# Never walkable, whatever else they say.
FORBIDDEN_HIGHWAY = {"motorway", "motorway_link", "trunk", "trunk_link",
                     "construction", "proposed", "raceway", "escape"}

# Tags worth carrying into the next stage.
KEEP_TAGS = ("highway", "footway", "name", "bridge", "tunnel", "layer",
             "foot", "access", "area", "service", "width", "covered",
             "indoor", "crossing", "surface", "lanes", "oneway")

WEST, SOUTH, EAST, NORTH = -74.2700, 40.4800, -73.6900, 40.9300


def walkable(tags):
    highway = tags.get("highway")
    if highway is None or highway in FORBIDDEN_HIGHWAY:
        return False
    if highway not in WALKABLE:
        return False
    # An explicit "no" is the mapper telling us directly.
    if tags.get("foot") in ("no", "private"):
        return False
    if tags.get("access") in ("no", "private") and tags.get("foot") not in ("yes", "designated", "permissive"):
        return False
    # Indoor corridors and malls are not the street.
    if tags.get("indoor") == "yes":
        return False
    return True


def pass_one(path, out):
    """Ways worth keeping, and the node ids they need."""
    needed = set()
    kept = 0
    state = {"way": None, "nodes": None, "tags": None, "done": False}
    handle = open(out, "w")

    def start(name, attrs):
        if state["done"]:
            return
        if name == "way":
            state["way"] = int(attrs["id"])
            state["nodes"] = []
            state["tags"] = {}
        elif name == "nd" and state["way"] is not None:
            state["nodes"].append(int(attrs["ref"]))
        elif name == "tag" and state["way"] is not None:
            key = attrs.get("k")
            if key in KEEP_TAGS:
                state["tags"][key] = attrs.get("v")
        elif name == "relation":
            # Ways are finished; stop paying for the rest of the file.
            state["done"] = True

    def end(name):
        nonlocal kept
        if name != "way" or state["way"] is None:
            return
        tags, nodes = state["tags"], state["nodes"]
        if len(nodes) >= 2 and walkable(tags):
            handle.write(json.dumps({"i": state["way"], "n": nodes, "t": tags},
                                    separators=(",", ":")) + "\n")
            needed.update(nodes)
            kept += 1
        state["way"] = None

    parse(path, start, end, state)
    handle.close()
    return needed, kept


def pass_two(path, needed, out):
    """The coordinates of those node ids, as whole microdegrees."""
    ids = array("q")
    lats = array("i")
    lons = array("i")
    state = {"done": False}

    def start(name, attrs):
        if state["done"]:
            return
        if name == "node":
            nid = int(attrs["id"])
            if nid in needed:
                lat = float(attrs["lat"])
                lon = float(attrs["lon"])
                if SOUTH <= lat <= NORTH and WEST <= lon <= EAST:
                    ids.append(nid)
                    lats.append(int(round(lat * 1e6)))
                    lons.append(int(round(lon * 1e6)))
        elif name == "way":
            state["done"] = True

    parse(path, start, lambda name: None, state)

    with open(out, "w") as handle:
        for nid, lat, lon in zip(ids, lats, lons):
            handle.write(f"{nid} {lat} {lon}\n")
    return len(ids)


def parse(path, start, end, state):
    parser = xml.parsers.expat.ParserCreate()
    parser.StartElementHandler = start
    parser.EndElementHandler = end
    read = 0
    with gzip.open(path, "rb") as handle:
        while True:
            chunk = handle.read(1 << 22)
            if not chunk:
                break
            read += len(chunk)
            try:
                parser.Parse(chunk, False)
            except xml.parsers.expat.ExpatError:
                if state.get("done"):
                    break
                raise
            if state.get("done"):
                break
            if read % (1 << 28) < (1 << 22):
                print(f"  {read >> 20} MiB read", file=sys.stderr, flush=True)


def main():
    source = sys.argv[1]
    print("pass one: the walkable ways", file=sys.stderr, flush=True)
    needed, kept = pass_one(source, "ways.jsonl")
    print(f"  {kept} walkable ways, needing {len(needed)} nodes", file=sys.stderr, flush=True)
    print("pass two: their coordinates", file=sys.stderr, flush=True)
    found = pass_two(source, needed, "nodes.txt")
    print(f"  {found} nodes inside the city's box", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
