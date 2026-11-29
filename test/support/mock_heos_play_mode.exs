defmodule Droom.Test.MockHEOSPlayMode do
  @moduledoc """
  Minimal fake HEOS speaker answering `player/get_play_mode` with a fixed
  repeat/shuffle mode and acknowledging everything else; records every
  command received (see `commands/1`). `repeat` and `shuffle` select the
  reported mode.
  """

  use GenServer

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc "The port the fake speaker is listening on."
  def port(pid), do: GenServer.call(pid, :port)

  @doc "The host the fake speaker claims to be."
  def host(_pid), do: "127.0.0.1"

  @doc "The list of command strings received so far."
  def commands(pid), do: GenServer.call(pid, :commands)

  @impl true
  def init(opts) do
    repeat = Keyword.get(opts, :repeat, "off")
    shuffle = Keyword.get(opts, :shuffle, "off")
    listen_opts = [:binary, {:packet, :raw}, {:active, false}, {:reuseaddr, true}]

    with {:ok, listen_socket} <- :gen_tcp.listen(0, listen_opts) do
      {:ok, {_addr, port}} = :inet.sockname(listen_socket)
      fake = self()
      mode = %{repeat: repeat, shuffle: shuffle}

      spawn_link(fn ->
        {:ok, socket} = :gen_tcp.accept(listen_socket)
        loop(socket, fake, mode, "")
      end)

      {:ok, %{port: port, commands: []}}
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}
  def handle_call(:commands, _from, state), do: {:reply, state.commands, state}

  @impl true
  def handle_info({:command, command}, state) do
    {:noreply, %{state | commands: state.commands ++ [command]}}
  end

  defp loop(socket, fake, mode, buffer) do
    case :gen_tcp.recv(socket, 0, 10_000) do
      {:ok, data} ->
        buffer = buffer <> data

        {commands, rest} =
          buffer |> String.split("\r\n") |> Enum.split(-1)

        rest = hd(rest)

        Enum.each(commands, fn
          "" ->
            :ok

          command ->
            send(fake, {:command, command})
            :gen_tcp.send(socket, respond(command, mode))
        end)

        loop(socket, fake, mode, rest)

      {:error, _reason} ->
        :gen_tcp.close(socket)
    end
  end

  defp respond(command, mode) do
    path = command |> String.split("?") |> hd() |> String.trim_leading("heos://")

    body =
      if path == "player/get_play_mode" do
        "pid=1&repeat=#{mode.repeat}&shuffle=#{mode.shuffle}"
      else
        ""
      end

    Jason.encode!(%{
      "heos" => %{"command" => path, "result" => "success", "message" => body}
    }) <> "\r\n\r\n"
  end
end
