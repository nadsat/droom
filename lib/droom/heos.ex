defmodule Droom.HEOS do
  @moduledoc """
  Control Denon HEOS speakers over the HEOS CLI protocol.

  The HEOS CLI is a newline-terminated TCP protocol on port `1255`. A single
  connection to any speaker in the system exposes every player, group, queue
  and online service on the network, so one connection is enough to control a
  whole multi-room setup. There is no authentication.

  Speakers are located with SSDP discovery (`discover/1`, search target
  `urn:schemas-denon-com:device:ACT-Denon:1`) and controlled with `call/3` or
  the command helpers below.

  ## Example

      {:ok, [device | _]} = Droom.HEOS.discover()
      {:ok, conn} = Droom.HEOS.connect(device)
      {:ok, [player | _]} = Droom.HEOS.get_players(conn)

      Droom.HEOS.play(conn, player["pid"])
      Droom.HEOS.next(conn, player["pid"])
      Droom.HEOS.set_shuffle_mode(conn, player["pid"], "on")
      Droom.HEOS.volume(conn, player["pid"], 30)
      {:ok, %{"level" => level}} = Droom.HEOS.get_volume(conn, player["pid"])
  """

  alias Droom.HEOS.Connection
  alias Droom.Device

  @port 1255
  @search_target "urn:schemas-denon-com:device:ACT-Denon:1"
  @playlists_source_id 1025

  @repeat_modes ["on_all", "on_one", "off"]
  @shuffle_modes ["on", "off"]
  @add_criteria [:play_now, :play_next, :add_to_end, :replace_and_play]
  @add_criteria_ids %{play_now: 1, play_next: 2, add_to_end: 3, replace_and_play: 4}

  @type result :: Connection.result()
  @type add_criteria :: :play_now | :play_next | :add_to_end | :replace_and_play

  @doc """
  Discovers HEOS speakers via SSDP. See `Droom.UPnP.discover/1` for the
  available options (`:mx`, `:timeout`, ...).
  """
  @spec discover(keyword()) :: {:ok, [Device.t()]} | {:error, term()}
  def discover(opts \\ []) do
    Droom.UPnP.discover(Keyword.put(opts, :st, @search_target))
  end

  @doc """
  Opens a HEOS CLI connection to a speaker.

  `target` is a `Droom.Device` (as returned by `discover/1`) or the host
  (IP address or hostname) of any speaker in the system. Options include
  `:port` (default `1255`) and `:connect_timeout` (milliseconds).
  """
  @spec connect(Device.t() | String.t(), keyword()) ::
          {:ok, GenServer.server()} | {:error, term()}
  def connect(target, opts \\ [])

  def connect(%Device{host: host}, opts) when is_binary(host) do
    connect(host, opts)
  end

  def connect(%Device{}, _opts), do: {:error, :missing_host}

  def connect(host, opts) when is_binary(host) do
    start_connection(Keyword.put_new(opts, :host, host) |> Keyword.put_new(:port, @port))
  end

  def connect(_target, _opts), do: {:error, :invalid_target}

  @doc "Closes a HEOS connection."
  @spec close(GenServer.server()) :: :ok
  def close(conn), do: Connection.close(conn)

  @doc "Re-establishes a dropped HEOS connection."
  @spec reconnect(GenServer.server()) :: :ok | {:error, term()}
  def reconnect(conn), do: Connection.reconnect(conn)

  @doc """
  Sends a CLI command and waits for its response.

  `command` is a `command_group/command` path and `params` its attributes,
  e.g. `call(conn, "player/set_volume", %{"pid" => 1, "level" => 25})`. See
  `Droom.HEOS.Connection.call/4` for the return values.
  """
  @spec call(GenServer.server(), String.t(), map() | keyword() | nil) :: result()
  def call(conn, command, params \\ nil), do: Connection.call(conn, command, params)

  @doc "Subscribes the calling process to HEOS events (see `Droom.Events`)."
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: Droom.UPnP.subscribe(:heos)

  @doc "Unsubscribes the calling process from HEOS events."
  @spec unsubscribe() :: :ok | {:error, term()}
  def unsubscribe, do: Droom.UPnP.unsubscribe(:heos)

  @doc """
  Subscribes the calling process to HEOS events and enables change events.

  A convenience for progress displays: after this call the speaker pushes
  `event/player_now_playing_progress` messages, which
  `parse_progress_event/1` turns into position and duration values. See
  `subscribe/0` and `register_for_change_events/2`.
  """
  @spec subscribe_progress(GenServer.server()) :: :ok | {:error, term()}
  def subscribe_progress(conn) do
    with :ok <- subscribe(),
         :ok <- enable_change_events(conn) do
      :ok
    end
  end

  @doc "Asks the speaker to confirm the connection is still alive."
  @spec heart_beat(GenServer.server()) :: result()
  def heart_beat(conn), do: call(conn, "system/heart_beat")

  @doc """
  Starts or stops receiving change events from the speaker.

  `enable` is `"on"` (the default) or `"off"`. The speaker only sends
  `event/...` messages after change events have been enabled.
  """
  @spec register_for_change_events(GenServer.server(), String.t()) :: result()
  def register_for_change_events(conn, enable \\ "on") when enable in ["on", "off"] do
    call(conn, "system/register_for_change_events", %{"enable" => enable})
  end

  @doc "Returns all players in the system."
  @spec get_players(GenServer.server()) :: result()
  def get_players(conn), do: call(conn, "player/get_players")

  @doc "Returns information about one player."
  @spec get_player_info(GenServer.server(), term()) :: result()
  def get_player_info(conn, pid), do: call(conn, "player/get_player_info", %{"pid" => pid})

  @doc "Returns the play state of a player (`play`, `pause` or `stop`)."
  @spec get_play_state(GenServer.server(), term()) :: result()
  def get_play_state(conn, pid), do: call(conn, "player/get_play_state", %{"pid" => pid})

  @doc "Sets the play state of a player (`play`, `pause` or `stop`)."
  @spec set_play_state(GenServer.server(), term(), String.t()) :: result()
  def set_play_state(conn, pid, state),
    do: call(conn, "player/set_play_state", %{"pid" => pid, "state" => state})

  @doc "Starts playback on a player."
  @spec play(GenServer.server(), term()) :: result()
  def play(conn, pid), do: set_play_state(conn, pid, "play")

  @doc "Pauses playback on a player."
  @spec pause(GenServer.server(), term()) :: result()
  def pause(conn, pid), do: set_play_state(conn, pid, "pause")

  @doc "Stops playback on a player."
  @spec stop(GenServer.server(), term()) :: result()
  def stop(conn, pid), do: set_play_state(conn, pid, "stop")

  @doc "Toggles between play and pause on a player."
  @spec toggle_play_pause(GenServer.server(), term()) :: result()
  def toggle_play_pause(conn, pid), do: call(conn, "player/toggle_play_pause", %{"pid" => pid})

  @doc "Skips to the next track on a player."
  @spec next(GenServer.server(), term()) :: result()
  def next(conn, pid), do: call(conn, "player/play_next", %{"pid" => pid})

  @doc "Skips to the previous track on a player."
  @spec previous(GenServer.server(), term()) :: result()
  def previous(conn, pid), do: call(conn, "player/play_previous", %{"pid" => pid})

  @doc "Alias for `previous/2`."
  @spec prev(GenServer.server(), term()) :: result()
  def prev(conn, pid), do: previous(conn, pid)

  @doc """
  Seeks to `seconds` within the current track on a player.

  The HEOS CLI protocol has no seek command; seeking is done over UPnP
  AVTransport on the same speaker. `upnp_conn` is a `Droom.UPnP.Connection`
  for the speaker's AVTransport service (see `Droom.UPnP.connect/2`), not a
  HEOS CLI connection. `seconds` is the target position in seconds (integer
  or float; negatives are treated as `0`). Returns
  `{:error, {:upnp_error, code, description}}` on failure; not every source
  supports seeking.
  """
  @spec seek(GenServer.server(), number()) :: Droom.UPnP.Connection.result()
  def seek(upnp_conn, seconds) when is_number(seconds) do
    Droom.UPnP.AVTransport.seek(upnp_conn, "REL_TIME", format_rel_time(seconds))
  end

  @doc """
  Returns the repeat/shuffle play mode of a player, e.g.
  `{:ok, %{"repeat" => "off", "shuffle" => "off"}}`. Repeat is `on_all`,
  `on_one` or `off`; shuffle is `on` or `off`.
  """
  @spec get_play_mode(GenServer.server(), term()) :: result()
  def get_play_mode(conn, pid), do: call(conn, "player/get_play_mode", %{"pid" => pid})

  @doc """
  Sets the repeat and shuffle mode of a player.

  `repeat` is `on_all`, `on_one` or `off`; `shuffle` is `on` or `off`.
  """
  @spec set_play_mode(GenServer.server(), term(), String.t(), String.t()) :: result()
  def set_play_mode(conn, pid, repeat, shuffle)
      when repeat in @repeat_modes and shuffle in @shuffle_modes do
    call(conn, "player/set_play_mode", %{
      "pid" => pid,
      "repeat" => repeat,
      "shuffle" => shuffle
    })
  end

  @doc """
  Sets shuffle mode (`on` or `off`) of a player, keeping its current
  repeat mode. Use `set_play_mode/4` to set both at once.
  """
  @spec set_shuffle_mode(GenServer.server(), term(), String.t()) :: result()
  def set_shuffle_mode(conn, pid, shuffle) when shuffle in @shuffle_modes do
    case get_play_mode(conn, pid) do
      {:ok, mode} when is_map(mode) ->
        set_play_mode(conn, pid, Map.get(mode, "repeat") || "off", shuffle)

      {:ok, _other} ->
        set_play_mode(conn, pid, "off", shuffle)

      :ok ->
        set_play_mode(conn, pid, "off", shuffle)

      {:error, _reason} = error ->
        error
    end
  end

  @doc "Returns the current volume of a player (`0`..`100`)."
  @spec get_volume(GenServer.server(), term()) :: result()
  def get_volume(conn, pid), do: call(conn, "player/get_volume", %{"pid" => pid})

  @doc "Sets the volume of a player (`0`..`100`)."
  @spec set_volume(GenServer.server(), term(), non_neg_integer()) :: result()
  def set_volume(conn, pid, level) when is_integer(level) do
    call(conn, "player/set_volume", %{"pid" => pid, "level" => level})
  end

  @doc "Alias for `set_volume/3`."
  @spec volume(GenServer.server(), term(), non_neg_integer()) :: result()
  def volume(conn, pid, level), do: set_volume(conn, pid, level)

  @doc "Raises the volume of a player by one step."
  @spec volume_up(GenServer.server(), term()) :: result()
  def volume_up(conn, pid), do: call(conn, "player/volume_up", %{"pid" => pid})

  @doc "Lowers the volume of a player by one step."
  @spec volume_down(GenServer.server(), term()) :: result()
  def volume_down(conn, pid), do: call(conn, "player/volume_down", %{"pid" => pid})

  @doc "Returns the mute state of a player (`on` or `off`)."
  @spec get_mute(GenServer.server(), term()) :: result()
  def get_mute(conn, pid), do: call(conn, "player/get_mute", %{"pid" => pid})

  @doc "Sets the mute state of a player (`on` or `off`)."
  @spec set_mute(GenServer.server(), term(), String.t()) :: result()
  def set_mute(conn, pid, state) when state in ["on", "off"] do
    call(conn, "player/set_mute", %{"pid" => pid, "state" => state})
  end

  @doc "Returns the media currently playing on a player."
  @spec get_now_playing_media(GenServer.server(), term()) :: result()
  def get_now_playing_media(conn, pid),
    do: call(conn, "player/get_now_playing_media", %{"pid" => pid})

  @doc """
  Normalizes an `event/player_now_playing_progress` event.

  Takes an event tuple as broadcast on the `:heos` topic:

      {:heos_event, "event/player_now_playing_progress", params, payload}

  and returns `{:ok, %{pid: pid, position: position_ms, duration: duration_ms}}`
  with integer millisecond values, or `:error` for any other message. `pid` is
  normalized to an integer when the speaker reports one. `duration` is `0` for
  sources that do not report a length (for example live streams).
  """
  @spec parse_progress_event(term()) ::
          {:ok, %{pid: term(), position: non_neg_integer(), duration: non_neg_integer()}}
          | :error
  def parse_progress_event({:heos_event, "event/player_now_playing_progress", params, _payload})
      when is_map(params) do
    with {:ok, position} <- parse_milliseconds(Map.get(params, "cur_pos")),
         {:ok, duration} <- parse_milliseconds(Map.get(params, "duration")) do
      {:ok, %{pid: normalize_pid(Map.get(params, "pid")), position: position, duration: duration}}
    end
  end

  def parse_progress_event(_event), do: :error

  @doc """
  Returns the playback position from a UPnP renderer.

  The HEOS CLI has no "get position" command; position is only pushed as
  `event/player_now_playing_progress`. This polls the speaker's UPnP
  AVTransport service instead, which is useful as a fallback when progress
  events are missing (and also works for non-HEOS renderers). `upnp_conn` is a
  `Droom.UPnP.Connection` (see `Droom.UPnP.connect/2`), not a HEOS CLI
  connection.

  Returns `{:ok, %{position: position_ms, duration: duration_ms}}`; a value is
  `nil` when the renderer omits it or reports `NOT_IMPLEMENTED`. SOAP failures
  are returned as `{:error, {:upnp_error, code, description}}`.
  """
  @spec get_progress(GenServer.server()) ::
          {:ok, %{position: non_neg_integer() | nil, duration: non_neg_integer() | nil}}
          | Droom.UPnP.Connection.result()
  def get_progress(upnp_conn) do
    case Droom.UPnP.AVTransport.get_position_info(upnp_conn) do
      {:ok, info} ->
        {:ok,
         %{
           position: parse_upnp_time(Map.get(info, "RelTime")),
           duration: parse_upnp_time(Map.get(info, "TrackDuration"))
         }}

      other ->
        other
    end
  end

  @doc "Returns the queue of a player."
  @spec get_queue(GenServer.server(), term()) :: result()
  def get_queue(conn, pid), do: call(conn, "player/get_queue", %{"pid" => pid})

  @doc "Plays the queue with id `qid` on a player."
  @spec play_queue(GenServer.server(), term(), term()) :: result()
  def play_queue(conn, pid, qid),
    do: call(conn, "player/play_queue", %{"pid" => pid, "qid" => qid})

  @doc """
  Adds a container (album, playlist, folder, ...) to a player's queue.

  `source_id` and `container_id` are the `sid` and `cid` values returned when
  browsing the container. `action` controls where HEOS puts it:

    * `:play_now` — add it and start playing it immediately
    * `:play_next` — insert it after the currently playing item
    * `:add_to_end` (default) — append it to the end of the queue
    * `:replace_and_play` — clear the queue, add it and start playing

  To add a single track, use `add_track_to_queue/6`.
  """
  @spec add_to_queue(GenServer.server(), term(), term(), term(), add_criteria()) :: result()
  def add_to_queue(conn, pid, source_id, container_id, action \\ :add_to_end)
      when action in @add_criteria do
    call(conn, "browse/add_to_queue", %{
      "pid" => pid,
      "sid" => source_id,
      "cid" => container_id,
      "aid" => @add_criteria_ids[action]
    })
  end

  @doc """
  Adds a saved HEOS playlist to a player's queue.

  Shorthand for `add_to_queue(conn, pid, 1025, playlist_id, action)`; useful
  when rebuilding a playlist to add tracks to it. `action` accepts the same
  values as `add_to_queue/5`.
  """
  @spec add_playlist_to_queue(GenServer.server(), term(), term(), add_criteria()) :: result()
  def add_playlist_to_queue(conn, pid, playlist_id, action \\ :add_to_end)
      when action in @add_criteria do
    add_to_queue(conn, pid, @playlists_source_id, playlist_id, action)
  end

  @doc """
  Adds a single track to a player's queue.

  `source_id`, `container_id` and `media_id` are the `sid`, `cid` and `mid`
  values returned when browsing or searching the track's source. `action`
  accepts the same values as `add_to_queue/5`.
  """
  @spec add_track_to_queue(GenServer.server(), term(), term(), term(), term(), add_criteria()) ::
          result()
  def add_track_to_queue(conn, pid, source_id, container_id, media_id, action \\ :add_to_end)
      when action in @add_criteria do
    call(conn, "browse/add_to_queue", %{
      "pid" => pid,
      "sid" => source_id,
      "cid" => container_id,
      "mid" => media_id,
      "aid" => @add_criteria_ids[action]
    })
  end

  @doc """
  Removes one or more items from a player's queue.

  `queue_ids` may be a single queue id, a list of ids, or a comma-separated
  string. Queue ids come from `get_queue/2`.
  """
  @spec remove_from_queue(GenServer.server(), term(), term() | [term()]) :: result()
  def remove_from_queue(conn, pid, queue_ids) do
    call(conn, "player/remove_from_queue", %{"pid" => pid, "qid" => join_ids(queue_ids)})
  end

  @doc "Clears a player's queue."
  @spec clear_queue(GenServer.server(), term()) :: result()
  def clear_queue(conn, pid), do: call(conn, "player/clear_queue", %{"pid" => pid})

  @doc """
  Saves a player's current queue as a new HEOS playlist.

  `name` may be up to 128 characters. HEOS always creates a new playlist and
  cannot overwrite an existing one, so to add tracks to an existing playlist
  rebuild it in the queue (`add_to_queue/5` or `add_track_to_queue/6`), save it
  under a new name and delete the old playlist with `delete_playlist/2`.
  Playlists require a signed-in HEOS account.
  """
  @spec save_queue(GenServer.server(), term(), String.t()) :: result()
  def save_queue(conn, pid, name) when is_binary(name) do
    call(conn, "player/save_queue", %{"pid" => pid, "name" => name})
  end

  @doc """
  Returns the HEOS playlists of the signed-in account.

  Each item includes `"name"`, `"cid"` and `"playable"` fields; the `"cid"` is
  the playlist id used by `get_playlist/2`, `rename_playlist/3`,
  `delete_playlist/2` and `add_to_queue/5`.
  """
  @spec get_playlists(GenServer.server()) :: result()
  def get_playlists(conn) do
    call(conn, "browse/browse", %{"sid" => @playlists_source_id})
  end

  @doc """
  Returns the contents (tracks) of a HEOS playlist.

  HEOS returns at most 50–100 items per browse; when the payload's
  `"returned"` is smaller than `"count"`, request further pages with
  `call/3` and a `"range" => "start,end"` attribute.
  """
  @spec get_playlist(GenServer.server(), term()) :: result()
  def get_playlist(conn, playlist_id) do
    call(conn, "browse/browse", %{
      "sid" => @playlists_source_id,
      "cid" => playlist_id
    })
  end

  @doc "Renames a HEOS playlist. `name` may be up to 128 characters."
  @spec rename_playlist(GenServer.server(), term(), String.t()) :: result()
  def rename_playlist(conn, playlist_id, name) when is_binary(name) do
    call(conn, "browse/rename_playlist", %{
      "sid" => @playlists_source_id,
      "cid" => playlist_id,
      "name" => name
    })
  end

  @doc """
  Deletes a HEOS playlist.

  This is permanent, and `save_queue/3` cannot overwrite an existing playlist.
  """
  @spec delete_playlist(GenServer.server(), term()) :: result()
  def delete_playlist(conn, playlist_id) do
    call(conn, "browse/delete_playlist", %{
      "sid" => @playlists_source_id,
      "cid" => playlist_id
    })
  end

  @doc "Returns all groups in the system."
  @spec get_groups(GenServer.server()) :: result()
  def get_groups(conn), do: call(conn, "group/get_groups")

  @doc "Returns music sources."
  @spec get_music_sources(GenServer.server()) :: result()
  def get_music_sources(conn), do: call(conn, "browse/get_music_sources")

  @doc "Returns music_source by id."
  @spec get_music_source(GenServer.server(), Integer.t()) :: result()
  def get_music_source(conn, service_id),
    do: call(conn, "browse/browse", %{"sid" => service_id})

  @doc "Returns container info."
  @spec get_container_info(GenServer.server(), Integer.t(), String.t()) :: result()
  def get_container_info(conn, service_id, container_id),
    do: call(conn, "browse/browse", %{"sid" => service_id, "cid" => container_id})

  # Formats a number of seconds as UPnP REL_TIME ("H:MM:SS"); negatives clamp to zero.
  defp format_rel_time(seconds) do
    total = seconds |> round() |> max(0)
    hours = div(total, 3600)
    minutes = total |> rem(3600) |> div(60)
    secs = rem(total, 60)

    Enum.join([Integer.to_string(hours), pad_two(minutes), pad_two(secs)], ":")
  end

  defp pad_two(number), do: String.pad_leading(Integer.to_string(number), 2, "0")

  defp join_ids(ids) when is_list(ids), do: Enum.map_join(ids, ",", &to_string/1)
  defp join_ids(id), do: to_string(id)

  defp enable_change_events(conn) do
    case register_for_change_events(conn) do
      :ok -> :ok
      {:ok, _params} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp parse_milliseconds(value) do
    case parse_integer(value) do
      {:ok, ms} when ms >= 0 -> {:ok, ms}
      _ -> :error
    end
  end

  defp parse_integer(nil), do: :error
  defp parse_integer(value) when is_integer(value), do: {:ok, value}

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> {:ok, int}
      _ -> :error
    end
  end

  defp parse_integer(_value), do: :error

  defp normalize_pid(nil), do: nil

  defp normalize_pid(pid) when is_binary(pid) do
    case Integer.parse(pid) do
      {int, ""} -> int
      _ -> pid
    end
  end

  defp normalize_pid(pid), do: pid

  # Parses a UPnP time ("H:MM:SS" or "H:MM:SS.mmm") into milliseconds.
  defp parse_upnp_time(value) when is_binary(value) do
    with [hours, minutes, seconds] <- String.split(value, ":"),
         {hours, ""} <- Integer.parse(hours),
         {minutes, ""} <- Integer.parse(minutes),
         {seconds, ""} <- Float.parse(seconds) do
      max(hours, 0) * 3_600_000 + max(minutes, 0) * 60_000 + round(seconds * 1000)
    else
      _ -> nil
    end
  end

  defp parse_upnp_time(_value), do: nil

  defp start_connection(opts) do
    case Process.whereis(Droom.HEOSSupervisor) do
      nil -> Connection.start_link(opts)
      _ -> DynamicSupervisor.start_child(Droom.HEOSSupervisor, {Connection, opts})
    end
  end
end
