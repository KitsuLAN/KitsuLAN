defmodule Kitsulan.Link.V1.ShortLink do
  use Protobuf,
    full_name: "kitsulan.link.v1.ShortLink",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :target, 0

  field :code, 1, type: :string
  field :path, 2, type: :string, oneof: 0
  field :url, 3, type: :string, oneof: 0
  field :author_id, 4, type: :fixed64, json_name: "authorId"
  field :created_at_ms, 5, type: :int64, json_name: "createdAtMs"
  field :expires_at_ms, 6, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Link.V1.CreateShortLinkRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.CreateShortLinkRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :target, 0

  field :path, 1, type: :string, oneof: 0
  field :url, 2, type: :string, oneof: 0
end

defmodule Kitsulan.Link.V1.CreateShortLinkResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.CreateShortLinkResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :link, 1, type: Kitsulan.Link.V1.ShortLink
  field :created, 2, type: :bool
end

defmodule Kitsulan.Link.V1.ResolveShortLinkRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.ResolveShortLinkRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Link.V1.ResolveShortLinkResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.ResolveShortLinkResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :link, 1, type: Kitsulan.Link.V1.ShortLink
end

defmodule Kitsulan.Link.V1.ListShortLinksRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.ListShortLinksRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Link.V1.ListShortLinksResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.ListShortLinksResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :links, 1, repeated: true, type: Kitsulan.Link.V1.ShortLink
end

defmodule Kitsulan.Link.V1.DeleteShortLinkRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.DeleteShortLinkRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Link.V1.DeleteShortLinkResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.DeleteShortLinkResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Link.V1.SharedTheme do
  use Protobuf,
    full_name: "kitsulan.link.v1.SharedTheme",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :created_at_ms, 2, type: :int64, json_name: "createdAtMs"
  field :size_bytes, 3, type: :uint32, json_name: "sizeBytes"
end

defmodule Kitsulan.Link.V1.ShareThemeRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.ShareThemeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :css, 1, type: :string
end

defmodule Kitsulan.Link.V1.ShareThemeResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.ShareThemeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :theme, 1, type: Kitsulan.Link.V1.SharedTheme
end

defmodule Kitsulan.Link.V1.ListSharedThemesRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.ListSharedThemesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Link.V1.ListSharedThemesResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.ListSharedThemesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :themes, 1, repeated: true, type: Kitsulan.Link.V1.SharedTheme
end

defmodule Kitsulan.Link.V1.RevokeSharedThemeRequest do
  use Protobuf,
    full_name: "kitsulan.link.v1.RevokeSharedThemeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Link.V1.RevokeSharedThemeResponse do
  use Protobuf,
    full_name: "kitsulan.link.v1.RevokeSharedThemeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end
