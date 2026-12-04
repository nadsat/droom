defmodule Droom.HEOSTest do
  use ExUnit.Case, async: false

  alias Droom.HEOS
  alias Droom.Test.{MockHEOS, MockHEOSPlayMode, MockHEOSResponder, MockUPnP}

  setup do
    {:ok, fake} = MockHEOS.start_link()
    {:ok, conn} = HEOS.connect(MockHEOS.host(fake), port: MockHEOS.port(fake))
    %{fake: fake, conn: conn}
  end

  test "connects and confirms with heart_beat", %{conn: conn} do
    assert HEOS.heart_beat(conn) == :ok
  end

  test "get_players returns the player list", %{conn: conn} do
    assert {:ok, [player | _]} = HEOS.get_players(conn)
    assert player["name"] == "Kitchen"
    assert player["pid"] == 1
  end

  test "get_play_state and set_play_state", %{fake: fake, conn: conn} do
    assert {:ok, %{"pid" => 1, "state" => "play"}} = HEOS.get_play_state(conn, 1)

    assert HEOS.set_play_state(conn, 1, "pause") == :ok
    assert HEOS.play(conn, 1) == :ok
    assert HEOS.pause(conn, 1) == :ok
    assert HEOS.stop(conn, 1) == :ok

    assert commands(fake) == [
             "heos://player/get_play_state?pid=1",
             "heos://player/set_play_state?pid=1&state=pause",
             "heos://player/set_play_state?pid=1&state=play",
             "heos://player/set_play_state?pid=1&state=pause",
             "heos://player/set_play_state?pid=1&state=stop"
           ]
  end

  test "get_now_playing_media returns track fields", %{conn: conn} do
    assert {:ok, media} = HEOS.get_now_playing_media(conn, 1)
    assert media["song"] == "Test Song"
    assert media["artist"] == "Test Artist"
  end

  test "volume get and set", %{fake: fake, conn: conn} do
    assert {:ok, %{"level" => 30, "mute" => "off", "pid" => 1}} = HEOS.get_volume(conn, 1)
    assert HEOS.set_volume(conn, 1, 42) == :ok
    assert HEOS.volume_up(conn, 1) == :ok
    assert HEOS.volume_down(conn, 1) == :ok

    assert commands(fake) == [
             "heos://player/get_volume?pid=1",
             "heos://player/set_volume?level=42&pid=1",
             "heos://player/volume_up?pid=1",
             "heos://player/volume_down?pid=1"
           ]
  end

  test "next and prev skip tracks", %{fake: fake, conn: conn} do
    assert HEOS.next(conn, 1) == :ok
    assert HEOS.prev(conn, 1) == :ok
    assert HEOS.previous(conn, 1) == :ok

    assert commands(fake) == [
             "heos://player/play_next?pid=1",
             "heos://player/play_previous?pid=1",
             "heos://player/play_previous?pid=1"
           ]
  end

  test "get_play_mode and set_play_mode", %{fake: fake, conn: conn} do
    assert HEOS.get_play_mode(conn, 1) == :ok
    assert HEOS.set_play_mode(conn, 1, "on_one", "on") == :ok
    assert HEOS.set_play_mode(conn, 1, "off", "off") == :ok

    assert commands(fake) == [
             "heos://player/get_play_mode?pid=1",
             "heos://player/set_play_mode?pid=1&repeat=on_one&shuffle=on",
             "heos://player/set_play_mode?pid=1&repeat=off&shuffle=off"
           ]
  end

  test "set_shuffle_mode keeps current repeat", %{fake: fake, conn: conn} do
    assert HEOS.set_shuffle_mode(conn, 1, "on") == :ok

    assert commands(fake) == [
             "heos://player/get_play_mode?pid=1",
             "heos://player/set_play_mode?pid=1&repeat=off&shuffle=on"
           ]
  end

  test "set_shuffle_mode preserves the repeat mode reported by the speaker" do
    {:ok, fake} = MockHEOSPlayMode.start_link(repeat: "on_all", shuffle: "off")
    {:ok, conn} = HEOS.connect(MockHEOSPlayMode.host(fake), port: MockHEOSPlayMode.port(fake))

    assert {:ok, %{"repeat" => "on_all", "shuffle" => "off"}} = HEOS.get_play_mode(conn, 1)
    assert HEOS.set_shuffle_mode(conn, 1, "on") == :ok

    assert MockHEOSPlayMode.commands(fake) == [
             "heos://player/get_play_mode?pid=1",
             "heos://player/get_play_mode?pid=1",
             "heos://player/set_play_mode?pid=1&repeat=on_all&shuffle=on"
           ]
  end

  test "set_play_mode rejects invalid modes", %{conn: conn} do
    assert_raise FunctionClauseError, fn -> HEOS.set_play_mode(conn, 1, "sometimes", "on") end
    assert_raise FunctionClauseError, fn -> HEOS.set_play_mode(conn, 1, "off", "maybe") end
    assert_raise FunctionClauseError, fn -> HEOS.set_shuffle_mode(conn, 1, "maybe") end
  end

  test "seek issues a UPnP REL_TIME seek on AVTransport", %{fake: _fake} do
    {:ok, upnp_fake} = MockUPnP.start_link()
    {:ok, upnp} = Droom.UPnP.connect(MockUPnP.description_url(upnp_fake))

    assert HEOS.seek(upnp, 83) == :ok
    assert HEOS.seek(upnp, 90.7) == :ok
    assert HEOS.seek(upnp, 3600 + 83) == :ok
    assert HEOS.seek(upnp, -5) == :ok

    targets =
      upnp_fake
      |> MockUPnP.requests()
      |> Enum.filter(&(&1.method == "POST"))
      |> Enum.map(fn request ->
        [_, target] = Regex.run(~r|<Target>([^<]*)</Target>|, request.body)
        target
      end)

    assert targets == ["0:01:23", "0:01:31", "1:01:23", "0:00:00"]

    assert Enum.all?(MockUPnP.requests(upnp_fake), fn request ->
             request.method != "POST" or request.headers["soapaction"] =~ "#Seek"
           end)
  end

  test "volume alias sets volume", %{fake: fake, conn: conn} do
    assert HEOS.volume(conn, 1, 25) == :ok
    assert commands(fake) == ["heos://player/set_volume?level=25&pid=1"]
  end

  test "mute get and set", %{fake: fake, conn: conn} do
    assert {:ok, %{"state" => "off", "pid" => 1}} = HEOS.get_mute(conn, 1)
    assert HEOS.set_mute(conn, 1, "on") == :ok

    assert commands(fake) == [
             "heos://player/get_mute?pid=1",
             "heos://player/set_mute?pid=1&state=on"
           ]
  end

  test "get_queue and get_groups", %{conn: conn} do
    assert {:ok, %{"count" => 0}} = HEOS.get_queue(conn, 1)

    assert {:ok, [group]} = HEOS.get_groups(conn)
    assert group["gid"] == 101
    assert group["name"] == "Whole House"
  end

  test "adds containers and tracks to the queue", %{fake: fake, conn: conn} do
    assert HEOS.add_to_queue(conn, 1, 1025, "pl-1") == :ok
    assert HEOS.add_playlist_to_queue(conn, 1, "pl-2") == :ok
    assert HEOS.add_to_queue(conn, 1, 5, "Artist/All", :play_next) == :ok

    assert HEOS.add_track_to_queue(conn, 1, 8, "Artists/All", "song-1") == :ok

    assert HEOS.add_track_to_queue(conn, 1, 8, "Artists/All", "song-1", :replace_and_play) ==
             :ok

    assert commands(fake) == [
             "heos://browse/add_to_queue?aid=3&cid=pl-1&pid=1&sid=1025",
             "heos://browse/add_to_queue?aid=3&cid=pl-2&pid=1&sid=1025",
             "heos://browse/add_to_queue?aid=2&cid=Artist/All&pid=1&sid=5",
             "heos://browse/add_to_queue?aid=3&cid=Artists/All&mid=song-1&pid=1&sid=8",
             "heos://browse/add_to_queue?aid=4&cid=Artists/All&mid=song-1&pid=1&sid=8"
           ]
  end

  test "remove_from_queue accepts one id, a list, and a comma-separated string", %{
    fake: fake,
    conn: conn
  } do
    assert HEOS.remove_from_queue(conn, 1, 4) == :ok
    assert HEOS.remove_from_queue(conn, 1, [5, 6]) == :ok
    assert HEOS.remove_from_queue(conn, 1, "7,8") == :ok

    assert commands(fake) == [
             "heos://player/remove_from_queue?pid=1&qid=4",
             "heos://player/remove_from_queue?pid=1&qid=5,6",
             "heos://player/remove_from_queue?pid=1&qid=7,8"
           ]
  end

  test "clear_queue and save_queue", %{fake: fake, conn: conn} do
    assert HEOS.clear_queue(conn, 1) == :ok
    assert HEOS.save_queue(conn, 1, "Road Trip") == :ok

    assert commands(fake) == [
             "heos://player/clear_queue?pid=1",
             "heos://player/save_queue?name=Road Trip&pid=1"
           ]
  end

  test "playlist helpers list, browse, rename, and delete", %{fake: fake, conn: conn} do
    assert {:ok, [playlist | _]} = HEOS.get_playlists(conn)
    assert playlist["name"] == "Road Trip"
    assert playlist["cid"] == "pl-1"

    assert {:ok, [track | _]} = HEOS.get_playlist(conn, "pl-1")
    assert track["name"] == "Test Song"
    assert track["mid"] == "song-1"

    assert HEOS.rename_playlist(conn, "pl-1", "Road Trip 2") == :ok
    assert HEOS.delete_playlist(conn, "pl-1") == :ok

    assert commands(fake) == [
             "heos://browse/browse?sid=1025",
             "heos://browse/browse?cid=pl-1&sid=1025",
             "heos://browse/rename_playlist?cid=pl-1&name=Road Trip 2&sid=1025",
             "heos://browse/delete_playlist?cid=pl-1&sid=1025"
           ]
  end

  test "queue helpers reject unknown add criteria", %{conn: conn} do
    assert_raise FunctionClauseError, fn ->
      apply(HEOS, :add_to_queue, [conn, 1, 5, "x", :sometimes])
    end

    assert_raise FunctionClauseError, fn ->
      apply(HEOS, :add_track_to_queue, [conn, 1, 5, "x", "y", :sometimes])
    end
  end

  test "surfaces HEOS errors" do
    {:ok, fake} = MockHEOS.start_link(fail: ["player/set_volume"])
    {:ok, conn} = HEOS.connect(MockHEOS.host(fake), port: MockHEOS.port(fake))

    assert {:error, {:heos_error, 7, "Command not executed"}} = HEOS.set_volume(conn, 1, 42)
  end

  test "waits through a 'command under process' response", %{conn: _conn} do
    {:ok, fake} = MockHEOS.start_link(defer: "player/get_play_state")
    {:ok, conn} = HEOS.connect(MockHEOS.host(fake), port: MockHEOS.port(fake))

    assert {:ok, %{"pid" => 1, "state" => "play"}} = HEOS.get_play_state(conn, 1)
  end

  test "returns the real data when the deferred ack carries a payload", %{conn: _conn} do
    {:ok, fake} =
      MockHEOS.start_link(defer: "browse/get_containers", defer_payload: true)

    {:ok, conn} = HEOS.connect(MockHEOS.host(fake), port: MockHEOS.port(fake))

    assert {:ok, [container | _]} = HEOS.call(conn, "browse/get_containers")
    assert container["type"] == "station"
  end

  test "broadcasts events after register_for_change_events", %{fake: fake, conn: conn} do
    HEOS.subscribe()
    assert HEOS.register_for_change_events(conn) == :ok

    assert_receive {:heos_event, "event/player_state_changed", %{"pid" => "1"},
                    %{"state" => "play"}},
                   1_000

    assert List.last(commands(fake)) ==
             "heos://system/register_for_change_events?enable=on"
  end

  test "subscribe_progress subscribes and enables change events", %{fake: fake, conn: conn} do
    assert HEOS.subscribe_progress(conn) == :ok

    assert_receive {:heos_event, "event/player_now_playing_progress", params, _payload}, 1_000

    assert HEOS.parse_progress_event(
             {:heos_event, "event/player_now_playing_progress", params, nil}
           ) == {:ok, %{pid: 1, position: 42_000, duration: 200_000}}

    assert List.last(commands(fake)) ==
             "heos://system/register_for_change_events?enable=on"
  end

  test "parse_progress_event normalizes progress events" do
    event =
      {:heos_event, "event/player_now_playing_progress",
       %{"pid" => "-1025465210", "cur_pos" => "278000", "duration" => "9361000"}, nil}

    assert HEOS.parse_progress_event(event) ==
             {:ok, %{pid: -1_025_465_210, position: 278_000, duration: 9_361_000}}
  end

  test "parse_progress_event keeps non-numeric pids and ignores other events" do
    event =
      {:heos_event, "event/player_now_playing_progress",
       %{"pid" => "group:1", "cur_pos" => "0", "duration" => "0"}, nil}

    assert HEOS.parse_progress_event(event) ==
             {:ok, %{pid: "group:1", position: 0, duration: 0}}

    assert HEOS.parse_progress_event(
             {:heos_event, "event/player_state_changed", %{"pid" => "1"}, nil}
           ) == :error

    assert HEOS.parse_progress_event(:not_an_event) == :error
  end

  test "parse_progress_event rejects missing or malformed values" do
    assert HEOS.parse_progress_event(
             {:heos_event, "event/player_now_playing_progress", %{"pid" => "1"}, nil}
           ) == :error

    assert HEOS.parse_progress_event(
             {:heos_event, "event/player_now_playing_progress",
              %{"pid" => "1", "cur_pos" => "soon", "duration" => "200000"}, nil}
           ) == :error
  end

  test "get_progress polls UPnP position info" do
    {:ok, upnp_fake} = MockUPnP.start_link()
    {:ok, upnp} = Droom.UPnP.connect(MockUPnP.description_url(upnp_fake))

    assert HEOS.get_progress(upnp) == {:ok, %{position: 42_000, duration: 200_000}}
  end

  test "reconnects after a dropped connection" do
    {:ok, fake} = MockHEOS.start_link(drop_after: "player/get_volume")
    {:ok, conn} = HEOS.connect(MockHEOS.host(fake), port: MockHEOS.port(fake))

    assert {:ok, %{"level" => 30}} = HEOS.get_volume(conn, 1)
    assert :ok = HEOS.reconnect(conn)
    assert HEOS.heart_beat(conn) == :ok
  end

  test "close stops the connection", %{conn: conn} do
    assert :ok = HEOS.close(conn)
    refute Process.alive?(conn)
  end

  describe "discover/1" do
    test "searches for the HEOS search target" do
      {:ok, responder} = MockHEOSResponder.start_link()

      opts = [
        target_ip: {127, 0, 0, 1},
        target_port: MockHEOSResponder.port(responder),
        source_port: 0,
        timeout: 1_500
      ]

      assert {:ok, [device]} = HEOS.discover(opts)
      assert device.usn =~ "denon-001"
      assert device.host == "192.168.1.10"
      assert device.port == 1255

      assert [request] = MockHEOSResponder.requests(responder)
      assert request =~ "ST: urn:schemas-denon-com:device:ACT-Denon:1"
    end
  end

  defp commands(fake), do: MockHEOS.commands(fake)
end
