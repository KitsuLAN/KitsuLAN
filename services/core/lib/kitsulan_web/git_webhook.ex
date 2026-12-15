defmodule KitsulanWeb.GitWebhook do
  @moduledoc "Р409. Короткие текстовые сводки без тела события и данных автора."
  import Plug.Conn, only: [get_req_header: 2]

  def parse(conn, provider, body) do
    with [event] when byte_size(event) in 1..80 <- get_req_header(conn, "x-#{provider}-event"),
         {:ok, id} <- delivery(conn, provider),
         {:ok, content} <- summary(provider, event, body) do
      {:ok, content, id && "#{provider}:#{id}"}
    else
      _ -> :invalid
    end
  end

  defp delivery(conn, provider) do
    header = if provider == "gitlab", do: "webhook-id", else: "x-#{provider}-delivery"

    case get_req_header(conn, header) do
      [] -> {:ok, nil}
      [id] when byte_size(id) in 1..128 -> {:ok, id}
      _ -> :invalid
    end
  end

  defp summary("gitlab", event, body) do
    project = field(body["project"], "path_with_namespace")
    attrs = body["object_attributes"]

    case event do
      e when e in ["Push Hook", "Tag Push Hook"] ->
        push(project, body)

      e when e in ["Issue Hook", "Merge Request Hook"] ->
        kind = if e == "Issue Hook", do: "Issue #", else: "MR !"
        ticket(project, kind, field(attrs, "iid"), field(attrs, "action"), attrs)

      "Release Hook" ->
        release(project, body["action"], body["tag"])

      _ ->
        {:ok, :ignore}
    end
  end

  defp summary(_, event, body) do
    repo = field(body["repository"], "full_name")

    case event do
      "push" ->
        push(repo, body)

      e when e in ["issues", "pull_request"] ->
        kind = if e == "issues", do: "Issue #", else: "PR #"
        item = if e == "issues", do: body["issue"], else: body["pull_request"]
        number = field(item, "number") || body["number"]

        action =
          if body["action"] == "closed" and field(item, "merged") == true,
            do: "merged",
            else: body["action"]

        ticket(repo, kind, number, action, item)

      "release" ->
        release(repo, body["action"], field(body["release"], "tag_name"))

      _ ->
        {:ok, :ignore}
    end
  end

  defp field(map, key) when is_map(map), do: map[key]
  defp field(_, _), do: nil

  defp push(repo, %{"ref" => ref, "after" => sha}) when is_binary(sha) do
    if Regex.match?(~r/\A[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?\z/, sha) do
      action =
        if String.trim(sha, "0") == "", do: "deleted", else: "push " <> binary_part(sha, 0, 8)

      render(repo, action, ref)
    else
      :invalid
    end
  end

  defp push(_, _), do: :invalid

  defp ticket(repo, kind, number, action, item) when is_integer(number) and number > 0 do
    with {:ok, verb} <- verb(action) do
      render(repo, "#{kind}#{number} #{verb}", field(item, "title"))
    end
  end

  defp ticket(_, _, _, _, _), do: :invalid

  defp release(repo, action, tag) do
    with {:ok, verb} <- verb(action), do: render(repo, "Release " <> verb, tag)
  end

  defp verb(value) when is_binary(value) do
    if Regex.match?(~r/\A[a-z_]{1,32}\z/, value), do: {:ok, value}, else: :invalid
  end

  defp verb(_), do: :invalid

  defp render(repo, action, detail) do
    with {:ok, name} <- label(repo), {:ok, text} <- label(detail) do
      {:ok, "`#{name}` · #{action} · `#{text}`"}
    end
  end

  defp label(value) when is_binary(value) do
    case value |> String.replace(~r/[\p{C}\s`\\]+/u, " ") |> String.trim() do
      "" -> :invalid
      clean -> {:ok, String.codepoints(clean) |> Enum.take(180) |> Enum.join()}
    end
  end

  defp label(_), do: :invalid
end
