defmodule KitsulanWeb.Rpc.Proto do
  @moduledoc """
  Доменные структуры ядра → сообщения контракта и обратно. Одно место для
  перечислений: атомы домена (`:invite_only`) против значений Protobuf
  (`:REGISTRATION_MODE_INVITE_ONLY`).
  """

  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Identity.V1, as: IdentityV1
  alias Kitsulan.Instance.V1, as: InstanceV1

  @registration %{
    open: :REGISTRATION_MODE_OPEN,
    invite_only: :REGISTRATION_MODE_INVITE_ONLY,
    closed: :REGISTRATION_MODE_CLOSED
  }

  @client_kinds %{
    unspecified: :CLIENT_KIND_UNSPECIFIED,
    desktop: :CLIENT_KIND_DESKTOP,
    web: :CLIENT_KIND_WEB,
    mobile: :CLIENT_KIND_MOBILE,
    bot: :CLIENT_KIND_BOT
  }

  @credential_kinds %{
    password: :CREDENTIAL_KIND_PASSWORD,
    passkey: :CREDENTIAL_KIND_PASSKEY,
    email: :CREDENTIAL_KIND_EMAIL,
    phone: :CREDENTIAL_KIND_PHONE
  }

  # --- Инстанс ---

  def instance_info(info), do: %Common.InstanceInfo{public_key: info.public_key, name: info.name}

  def registration(mode), do: Map.fetch!(@registration, mode)

  @doc "UNSPECIFIED и незаданное → nil: решает вызывающий."
  def registration_mode(nil), do: nil
  def registration_mode(:REGISTRATION_MODE_UNSPECIFIED), do: nil

  def registration_mode(value) do
    Enum.find_value(@registration, fn {mode, proto} -> if proto == value, do: mode end)
  end

  def limits(limits), do: struct!(InstanceV1.InstanceLimits, limits)

  # --- Личность ---

  def user(user) do
    %IdentityV1.User{
      user_id: user.id,
      handle: user.handle,
      display_name: user.display_name,
      avatar_blake3: user.avatar_blake3 || "",
      flags: user.flags
    }
  end

  def session(%{device: device, token: token}) do
    %IdentityV1.Session{token: token, device_id: device.id, expires_at_ms: 0}
  end

  def device(device, current_device_id) do
    %IdentityV1.Device{
      device_id: device.id,
      name: device.name,
      kind: Map.fetch!(@client_kinds, device.client_kind),
      last_seen_at_ms: to_ms(device.last_seen_at),
      current: device.id == current_device_id
    }
  end

  def credential(credential) do
    %IdentityV1.Credential{
      credential_id: credential.id,
      kind: Map.fetch!(@credential_kinds, credential.kind),
      label: credential.label,
      can_login: credential.can_login,
      can_recover: credential.can_recover,
      last_used_at_ms: to_ms(credential.last_used_at)
    }
  end

  @doc "Устройство из запроса входа: имя и `ClientInfo` (может отсутствовать)."
  def device_attrs(name, client) do
    client = client || %Common.ClientInfo{}

    kind =
      Enum.find_value(@client_kinds, :unspecified, fn {kind, proto} ->
        if proto == client.kind, do: kind
      end)

    %{name: name, client_kind: kind, client_version: client.version}
  end

  def to_ms(nil), do: 0
  def to_ms(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond)
end
