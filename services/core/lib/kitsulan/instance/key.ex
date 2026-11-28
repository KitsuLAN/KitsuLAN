defmodule Kitsulan.Instance.Key do
  @moduledoc """
  Ключ инстанса Ed25519 — его личность: по открытому ключу клиент хранит
  данные инстанса (`InstanceInfo.public_key`), им же подписываются паспорта
  Ambershard и позже — удостоверения федерации.

  Создаётся при первом запуске в каталоге данных (`:kitsulan, :data_dir`),
  файл `instance_ed25519` — 32 байта закрытого ключа, права 0600. Мастер-ключом
  не шифруется: он лежал бы в том же томе и ничего бы не защищал.
  """

  @file_name "instance_ed25519"
  @key {__MODULE__, :key}

  @doc "Загружает ключ или создаёт новый. Вызывается один раз при старте."
  @spec load!(Path.t()) :: :ok
  def load!(data_dir) do
    path = Path.join(data_dir, @file_name)

    secret =
      case File.read(path) do
        {:ok, <<secret::binary-size(32)>>} ->
          secret

        {:ok, other} ->
          raise "#{path}: ожидалось 32 байта ключа Ed25519, найдено #{byte_size(other)}"

        {:error, :enoent} ->
          secret = :crypto.strong_rand_bytes(32)
          File.mkdir_p!(data_dir)
          File.write!(path, secret)
          File.chmod!(path, 0o600)
          secret
      end

    {public, ^secret} = :crypto.generate_key(:eddsa, :ed25519, secret)
    :persistent_term.put(@key, {public, secret})
    publish_issuer(public)
  end

  # Kitsunebi доверяет паспортам этого ключа (Ш6а): в Compose ядро кладёт свой
  # `iss` в общий том, узел файлов читает его оттуда (`KITSUNEBI_TRUSTED_ISSUERS_FILE`).
  defp publish_issuer(public) do
    case Application.get_env(:kitsulan, :issuer_file) do
      nil ->
        :ok

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, "kitsulan:" <> Base.encode16(public, case: :lower) <> "\n")
    end
  end

  @doc "Открытый ключ, 32 байта."
  @spec public_key() :: <<_::256>>
  def public_key do
    {public, _secret} = :persistent_term.get(@key)
    public
  end

  @doc "Подпись Ed25519, 64 байта."
  @spec sign(iodata()) :: <<_::512>>
  def sign(message) do
    {_public, secret} = :persistent_term.get(@key)
    :crypto.sign(:eddsa, :none, message, [secret, :ed25519])
  end
end
