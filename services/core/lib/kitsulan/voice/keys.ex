defmodule Kitsulan.Voice.Keys do
  @moduledoc """
  API-ключ LiveKit (Ш7). Ключом и секретом ядро подписывает токены и вызовы Server API, тем же
  ключом LiveKit подписывает вебхуки.

  - Заданы `KITSULAN_LIVEKIT_API_KEY` и `KITSULAN_LIVEKIT_API_SECRET` — берутся они (свой
    LiveKit администратора).
  - Иначе — файл ключей LiveKit (`KITSULAN_LIVEKIT_KEYS_FILE`, в Compose — общий том с LiveKit):
    строка `kitsulan: <секрет>`. Файла нет — ядро создаёт его при первом запуске, права 0600 (их
    требует LiveKit).
  - Нет ни того, ни другого — голос выключен.
  """

  @key {__MODULE__, :keys}
  @key_name "kitsulan"

  @doc "Загрузить ключ или создать файл ключей. Вызывается один раз при старте."
  @spec load!() :: :ok
  def load! do
    config = Application.get_env(:kitsulan, :voice, [])

    keys =
      case {config[:api_key], config[:api_secret], config[:keys_file]} do
        {key, secret, _} when is_binary(key) and is_binary(secret) -> {key, secret}
        {_, _, path} when is_binary(path) -> from_file!(path)
        _ -> nil
      end

    :persistent_term.put(@key, keys)
  end

  @doc "Ключ загружен — голос можно включать."
  @spec loaded?() :: boolean()
  def loaded?, do: :persistent_term.get(@key, nil) != nil

  @doc "Ключ и секрет."
  @spec get() :: {String.t(), String.t()}
  def get do
    case :persistent_term.get(@key, nil) do
      nil -> raise "ключ LiveKit не загружен"
      keys -> keys
    end
  end

  defp from_file!(path) do
    case File.read(path) do
      {:ok, text} ->
        case Regex.run(~r/^#{@key_name}:\s*(\S+)\s*$/m, text) do
          [_, secret] -> {@key_name, secret}
          nil -> raise "#{path}: нет строки «#{@key_name}: <секрет>»"
        end

      {:error, :enoent} ->
        # Узлы кластера в общем томе (Р342) — один создаёт, остальные читают.
        secret = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
        Kitsulan.FileOnce.read_or_create!(path, "#{@key_name}: #{secret}\n")
        from_file!(path)
    end
  end
end
