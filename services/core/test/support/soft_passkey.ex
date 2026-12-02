defmodule KitsulanWeb.SoftPasskey do
  @moduledoc """
  Программный ключ для тестов passkey (Ш5.5): ES256 на `:crypto`, ответы — как у браузера с
  `attestation: "none"`. Ключ сам себе счётчик подписей: `count:` задаёт следующее значение.
  """

  import Bitwise

  defstruct [
    :id,
    :public,
    :private,
    :user_handle,
    rp_id: "localhost",
    origin: "http://localhost:3000"
  ]

  @up 0x01
  @uv 0x04
  @at 0x40

  @doc "Новый ключ; `user_handle` — что браузер сохранит как `user.id`."
  def new(user_handle, opts \\ []) do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)

    struct!(__MODULE__,
      id: :crypto.strong_rand_bytes(16),
      public: public,
      private: private,
      user_handle: user_handle,
      rp_id: Keyword.get(opts, :rp_id, "localhost"),
      origin: Keyword.get(opts, :origin, "http://localhost:3000")
    )
  end

  @doc "Ответ на `navigator.credentials.create`: `{client_data_json, attestation_object}`."
  def attest(key, challenge, opts \\ []) do
    <<4, x::binary-size(32), y::binary-size(32)>> = key.public

    cose =
      CBOR.encode(%{
        1 => 2,
        3 => -7,
        -1 => 1,
        -2 => %CBOR.Tag{tag: :bytes, value: x},
        -3 => %CBOR.Tag{tag: :bytes, value: y}
      })

    flags = @up ||| uv(opts) ||| @at

    auth_data =
      rp_hash(key) <>
        <<flags, 0::32>> <>
        <<0::128, byte_size(key.id)::16>> <> key.id <> cose

    client_data = client_data("webauthn.create", challenge, key, opts)

    attestation =
      CBOR.encode(%{
        "fmt" => "none",
        "attStmt" => %{},
        "authData" => %CBOR.Tag{tag: :bytes, value: auth_data}
      })

    {client_data, attestation}
  end

  @doc "Ответ на `navigator.credentials.get` — поля `PasskeyAssertion`."
  def assert(key, challenge, opts \\ []) do
    count = Keyword.get(opts, :count, 0)
    auth_data = rp_hash(key) <> <<@up ||| uv(opts), count::32>>
    client_data = client_data("webauthn.get", challenge, key, opts)
    message = auth_data <> :crypto.hash(:sha256, client_data)
    signature = :crypto.sign(:ecdsa, :sha256, message, [key.private, :prime256v1])

    %{
      challenge: challenge,
      credential_id: key.id,
      client_data_json: client_data,
      authenticator_data: auth_data,
      signature: signature,
      user_handle: key.user_handle
    }
  end

  defp uv(opts), do: if(Keyword.get(opts, :verified, true), do: @uv, else: 0)

  defp rp_hash(key), do: :crypto.hash(:sha256, key.rp_id)

  defp client_data(type, challenge, key, opts) do
    JSON.encode!(%{
      "type" => type,
      "challenge" => Base.url_encode64(challenge, padding: false),
      "origin" => Keyword.get(opts, :origin, key.origin),
      "crossOrigin" => false
    })
  end
end
