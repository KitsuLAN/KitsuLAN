defmodule Kitsulan.Instance.Key do
  @moduledoc """
  Ключ инстанса — его личность. С Р366 составной: Ed25519 и ML-DSA-44, вместе — MLDSA44-Ed25519
  по RFC 10073 (позже — FN-DSA-512 + Ed25519, когда FN-DSA выйдет стандартом и появится в OpenSSL).

  - **Ed25519** — файл `instance_ed25519`, 32 байта закрытого ключа. По открытому ключу клиент
    узнаёт инстанс (`InstanceInfo.public_key`); им подписываются паспорта Kitsunebi — до FN-DSA
    только им (`sign/1`).
  - **ML-DSA-44** — файл `instance_mldsa44`, 32 байта зерна (FIPS 204, как закрытый ключ в
    RFC 10073): постквантовая половина. Открытый ключ — `InstanceInfo.mldsa44_public_key` со
    связкой (`binding/0`) — подписью Ed25519: кто знает инстанс по Ed25519, принимает по ней и
    вторую половину.
  - **Составная подпись** (`composite_sign/2`, `composite_verify/4`) — для долгоживущего:
    удостоверений федерации.

  Файлы создаются при старте, если их нет (ML-DSA у работающего инстанса — при обновлении), в
  каталоге данных (`:kitsulan, :data_dir`), права 0600. Мастер-ключом не шифруются: он лежал бы
  в том же томе и ничего бы не защищал.
  """

  alias Kitsulan.Instance.Native

  @ed25519_file "instance_ed25519"
  @mldsa44_file "instance_mldsa44"
  @key {__MODULE__, :key}

  # RFC 10073, разделы 2.1 и 6: префикс всех составных подписей и метка MLDSA44-Ed25519-SHA512 —
  # она же контекст ML-DSA.
  @prefix "CompositeAlgorithmSignatures2025"
  @label "COMPSIG-MLDSA44-Ed25519-SHA512"
  @mldsa44_public_bytes 1312
  @mldsa44_signature_bytes 2420

  # Что подписывает связка: метка, открытый ключ ML-DSA-44, открытый ключ Ed25519.
  @binding_label "kitsulan instance key binding MLDSA44-Ed25519"

  @doc "Загружает ключи или создаёт новые. Вызывается один раз при старте."
  @spec load!(Path.t()) :: :ok
  def load!(data_dir) do
    ed_secret = read_or_create!(data_dir, @ed25519_file, "Ed25519")
    {ed_public, ^ed_secret} = :crypto.generate_key(:eddsa, :ed25519, ed_secret)

    seed = read_or_create!(data_dir, @mldsa44_file, "ML-DSA-44")
    {:ok, {mldsa_public, mldsa_secret}} = Native.mldsa44_keypair(seed)

    binding =
      :crypto.sign(:eddsa, :none, binding_message(ed_public, mldsa_public), [ed_secret, :ed25519])

    :persistent_term.put(@key, %{
      ed_public: ed_public,
      ed_secret: ed_secret,
      mldsa_public: mldsa_public,
      mldsa_secret: mldsa_secret,
      binding: binding
    })

    publish_issuer(ed_public)
  end

  # Узлы кластера в общем томе (Р342) — один создаёт, остальные читают.
  defp read_or_create!(data_dir, name, what) do
    path = Path.join(data_dir, name)

    case Kitsulan.FileOnce.read_or_create!(path, :crypto.strong_rand_bytes(32)) do
      <<secret::binary-size(32)>> -> secret
      other -> raise "#{path}: ожидалось 32 байта ключа #{what}, найдено #{byte_size(other)}"
    end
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

  @doc "Открытый ключ Ed25519, 32 байта."
  @spec public_key() :: <<_::256>>
  def public_key, do: key().ed_public

  @doc "Подпись Ed25519, 64 байта: паспорта Kitsunebi."
  @spec sign(iodata()) :: <<_::512>>
  def sign(message), do: :crypto.sign(:eddsa, :none, message, [key().ed_secret, :ed25519])

  @doc "Раздельные псевдонимы для отзыва в пространстве и подсчёта копий файла."
  def swarm_alias(kind, scope, user) when kind in [:namespace, :resource] do
    secret = :crypto.mac(:hmac, :sha256, key().ed_secret, "kitsulan/swarm/v4")

    :crypto.mac(
      :hmac,
      :sha256,
      secret,
      Jason.encode!([Atom.to_string(kind), scope, to_string(user)])
    )
    |> Base.url_encode64(padding: false)
  end

  @doc "Открытый ключ ML-DSA-44, 1312 байт."
  @spec mldsa44_public_key() :: binary()
  def mldsa44_public_key, do: key().mldsa_public

  @doc """
  Связка: подпись Ed25519 над `binding_message/2` — по ней знающий инстанс по Ed25519 принимает
  открытый ключ ML-DSA-44.
  """
  @spec binding() :: <<_::512>>
  def binding, do: key().binding

  @doc "Что подписывает связка (`InstanceInfo.key_binding`)."
  @spec binding_message(binary(), binary()) :: binary()
  def binding_message(ed_public, mldsa_public),
    do: @binding_label <> mldsa_public <> ed_public

  @doc "Составной открытый ключ (RFC 10073, раздел 4): ML-DSA-44, затем Ed25519 — 1344 байта."
  @spec composite_public_key() :: binary()
  def composite_public_key, do: key().mldsa_public <> key().ed_public

  @doc """
  Составная подпись MLDSA44-Ed25519-SHA512 (RFC 10073, раздел 2.1): ML-DSA-44 (с контекстом —
  меткой), затем Ed25519 — 2484 байта. `context` — до 255 байт.
  """
  @spec composite_sign(iodata(), binary()) :: binary()
  def composite_sign(message, context \\ "") when byte_size(context) <= 255 do
    %{mldsa_secret: mldsa_secret, ed_secret: ed_secret} = key()
    m = composite_message(message, context)
    mldsa_sign(mldsa_secret, m, 3) <> :crypto.sign(:eddsa, :none, m, [ed_secret, :ed25519])
  end

  # Выборка отказа ML-DSA не уложилась в предел попыток библиотеки — с другими случайными байтами.
  defp mldsa_sign(secret, m, attempts) do
    case Native.mldsa44_sign(secret, m, @label, :crypto.strong_rand_bytes(32)) do
      {:ok, signature} -> signature
      {:error, :rejected} when attempts > 1 -> mldsa_sign(secret, m, attempts - 1)
    end
  end

  @doc """
  Проверка составной подписи (RFC 10073, раздел 2.2): верны обе половины. Ключ или подпись не
  того размера, `context` длиннее 255 байт — `false`.
  """
  @spec composite_verify(binary(), iodata(), binary(), binary()) :: boolean()
  def composite_verify(public_key, message, signature, context \\ "")

  def composite_verify(
        <<mldsa_public::binary-size(@mldsa44_public_bytes), ed_public::binary-size(32)>>,
        message,
        <<mldsa_signature::binary-size(@mldsa44_signature_bytes), ed_signature::binary-size(64)>>,
        context
      )
      when byte_size(context) <= 255 do
    m = composite_message(message, context)

    Native.mldsa44_verify(mldsa_public, m, @label, mldsa_signature) and
      :crypto.verify(:eddsa, :none, m, ed_signature, [ed_public, :ed25519])
  end

  def composite_verify(_public_key, _message, _signature, _context), do: false

  # M' := Prefix || Label || len(ctx) || ctx || SHA512(M)
  defp composite_message(message, context),
    do:
      IO.iodata_to_binary([
        @prefix,
        @label,
        byte_size(context),
        context,
        :crypto.hash(:sha512, message)
      ])

  defp key, do: :persistent_term.get(@key)
end
