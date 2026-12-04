# Droom
This is a WIP Elixir library for controlling UPnP/DLNA media renderers and Denon HEOS speakers.
UPnP/DLNA devices are controlled over plain SOAP/HTTP, while Denon HEOS speakers are controlled over the HEOS CLI protocol.

The top-level `Droom` module is the common entry point for protocol-agnostic
operations: `Droom.discover/1` runs a one-shot SSDP search and
`Droom.subscribe/1` / `Droom.unsubscribe/1` attach to the discovery and HEOS
event topics.

## UPnP/DLNA

Devices are located with SSDP discovery (`Droom.UPnP.discover/1`,
`Droom.UPnP.start_discovery/1`) and controlled through the standard UPnP
services:

  * **AVTransport** — `SetAVTransportURI`, `Play`, `Pause`, `Stop`, `Seek`,
    `Next`, `Previous`, `GetTransportInfo`, `GetPositionInfo`, `GetMediaInfo`
  * **RenderingControl** — `GetVolume`, `SetVolume`, `GetMute`, `SetMute`

## HEOS

HEOS speakers expose the HEOS CLI, a newline-terminated TCP protocol on port
`1255`. A single connection to any speaker in the system controls every
player, group and queue on the network. Speakers are discovered via SSDP
(`urn:schemas-denon-com:device:ACT-Denon:1`) with `Droom.HEOS.discover/1`.

Commands available on `Droom.HEOS`:

  * players — `get_players/1`, `get_player_info/2`, `get_play_state/2`,
    `set_play_state/3`, `play/2`, `pause/2`, `stop/2`, `toggle_play_pause/2`,
    `next/2`, `prev/2`, `previous/2`, `get_now_playing_media/2`
  * queue — `get_queue/2`, `play_queue/3`, `add_to_queue/5`,
    `add_track_to_queue/6`, `remove_from_queue/3`, `clear_queue/2`,
    `save_queue/3`
  * playlists — `add_playlist_to_queue/4`, `get_playlists/1`, `get_playlist/2`,
    `rename_playlist/3`, `delete_playlist/2`
  * shuffle/repeat — `get_play_mode/2`, `set_play_mode/4`, `set_shuffle_mode/3`
  * progress — `subscribe_progress/1`, `parse_progress_event/1`,
    `get_progress/1` (UPnP polling fallback)
  * seek — `seek/2` (the HEOS CLI has no seek; seeks over UPnP AVTransport
    `REL_TIME` on a `Droom.UPnP.Connection` to the same speaker; not all
    sources support seeking)
  * volume — `get_volume/2`, `set_volume/3`, `volume/3`, `volume_up/2`,
    `volume_down/2`, `get_mute/2`, `set_mute/3`
  * groups — `get_groups/1`
  * system — `heart_beat/1`, `register_for_change_events/2`,
    `reconnect/1`, `close/1`

Change events are broadcast on the `:heos` topic after
`register_for_change_events/2`; subscribe with `Droom.HEOS.subscribe/0`.


### Key behaviors:

- One SOAP action per call; the connection holds the AVTransport and
  RenderingControl control URLs extracted from the device description.
- Relative control URLs are resolved against the description URL.
- SOAP faults (HTTP 500 with an `UPnPError` body) surface as
  `{:error, {:upnp_error, code, description}}`.
- HEOS commands are serialized over a single TCP connection and correlated
  by their echoed command name; HEOS errors surface as
  `{:error, {:heos_error, code, text}}`.
- Unsolicited HEOS change events (`event/...`) are broadcast on the `:heos`
  topic as `{:heos_event, command, params, payload}`.

## Usage

### UPnP

```elixir
{:ok, [device | _]} = Droom.UPnP.discover()
{:ok, conn} = Droom.UPnP.connect(device)

Droom.UPnP.AVTransport.set_av_transport_uri(conn, "http://media.example.com/song.mp3")
Droom.UPnP.AVTransport.play(conn)

{:ok, %{"level" => volume}} = Droom.UPnP.RenderingControl.get_volume(conn)
Droom.UPnP.RenderingControl.set_volume(conn, 30)
```

### HEOS

```elixir
{:ok, [device | _]} = Droom.HEOS.discover()
{:ok, conn} = Droom.HEOS.connect(device)

{:ok, [player | _]} = Droom.HEOS.get_players(conn)
Droom.HEOS.play(conn, player["pid"])
{:ok, %{"level" => volume}} = Droom.HEOS.get_volume(conn, player["pid"])
```

### Queue and playlists

```elixir
# sid/cid/mid come from browsing a source
Droom.HEOS.add_track_to_queue(conn, pid, sid, cid, mid, :add_to_end)
Droom.HEOS.add_playlist_to_queue(conn, pid, playlist_cid)
Droom.HEOS.save_queue(conn, pid, "Road Trip")

{:ok, playlists} = Droom.HEOS.get_playlists(conn)
{:ok, tracks} = Droom.HEOS.get_playlist(conn, playlist_cid)
Droom.HEOS.rename_playlist(conn, playlist_cid, "New name")
Droom.HEOS.delete_playlist(conn, playlist_cid)
```

HEOS cannot add a track to an existing saved playlist. Rebuild it instead:
load it into the queue, append the track, `save_queue/3` under a new name,
then delete the old playlist.

### Progress and seeking

The HEOS CLI has no "get position" command. Progress is pushed as
`event/player_now_playing_progress` after change events are enabled;
`subscribe_progress/1` does both and `parse_progress_event/1` normalizes the
event into milliseconds:

```elixir
:ok = Droom.HEOS.subscribe_progress(conn)

receive do
  {:heos_event, "event/player_now_playing_progress", _params, _payload} = event ->
    {:ok, %{pid: pid, position: position, duration: duration}} =
      Droom.HEOS.parse_progress_event(event)

    # position/duration are milliseconds; duration is 0 for live streams.
    IO.inspect({pid, position, duration})
end
```

Track metadata comes from `get_now_playing_media/2`; `event/player_state_changed`
and `event/player_now_playing_changed` tell you when to pause the bar or reset
it.

For a polling fallback (or a non-HEOS renderer), use UPnP on the same speaker.
Both `get_progress/1` and `seek/2` take a `Droom.UPnP.Connection`, not a HEOS
CLI connection:

```elixir
{:ok, upnp} = Droom.UPnP.connect(device)

{:ok, %{position: position, duration: duration}} = Droom.HEOS.get_progress(upnp)
Droom.HEOS.seek(upnp, 83)
```

`get_progress/1` returns `nil` for values the renderer omits or reports as
`NOT_IMPLEMENTED`; `seek/2` is only supported by sources that can seek.

## Continuous discovery

```elixir
{:ok, discovery} = Droom.UPnP.start_discovery()
Droom.subscribe(:discovery)

receive do
  {:device_found, device} -> IO.inspect(device)
  {:device_lost, usn, device} -> IO.inspect({usn, device})
end
```

## Music resources
```elixir
{:ok, resources}= Droom.HEOS.get_music_sources(conn)
[rm |_]=resources |> Enum.filter(fn r -> r["name"]=="Tidal" end)
Droom.HEOS.get_music_source(conn, rm["sid"])
```
