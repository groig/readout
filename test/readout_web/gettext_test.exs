defmodule ReadoutWeb.GettextTest do
  @moduledoc """
  Spanish must stay complete: every message in the templates has a reviewed
  (non-fuzzy) translation. Run `mix gettext.extract --merge` and translate
  when this fails.
  """
  use ExUnit.Case, async: true

  @templates Path.wildcard(Path.expand("../../priv/gettext/*.pot", __DIR__))
  @es Path.expand("../../priv/gettext/es/LC_MESSAGES", __DIR__)

  for template <- @templates do
    domain = Path.basename(template, ".pot")

    test "es/#{domain}.po translates every message in #{domain}.pot" do
      template = Expo.PO.parse_file!(unquote(template))
      po = Expo.PO.parse_file!(Path.join(@es, unquote(domain) <> ".po"))

      translated =
        for message <- po.messages,
            not Expo.Message.has_flag?(message, "fuzzy"),
            complete?(message),
            into: MapSet.new(),
            do: Expo.Message.key(message)

      missing =
        for message <- template.messages,
            not MapSet.member?(translated, Expo.Message.key(message)),
            do: IO.iodata_to_binary(message.msgid)

      assert missing == [],
             "untranslated or fuzzy in es/#{unquote(domain)}.po:\n" <> Enum.join(missing, "\n")
    end
  end

  defp complete?(%Expo.Message.Singular{msgstr: msgstr}), do: IO.iodata_to_binary(msgstr) != ""

  defp complete?(%Expo.Message.Plural{msgstr: msgstr}),
    do: Enum.all?(msgstr, fn {_n, str} -> IO.iodata_to_binary(str) != "" end)
end
