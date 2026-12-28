defmodule PluteusWeb.CoreComponentsTest do
  @moduledoc "Core component variants are enumerated, and an unmapped variant raises."

  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias PluteusWeb.CoreComponents

  describe "A.9.5. A variant set is enumerated and an unmapped one raises" do
    test "every button variant renders, and an unmapped one raises" do
      for variant <- ~w(bare subtle strong solid primary) do
        assert button(variant) =~ "<button"
      end

      assert_raise KeyError, fn -> button("accent") end
    end

    test "a labelled control is built from the subtle rung and not the solid one" do
      assert button("strong") =~ "bg-fill-subtle"
      refute button("strong") =~ "bg-fill-solid"
      assert button("solid") =~ "bg-fill-solid"
    end

    test "A.1.6 a control takes the density's control height by name" do
      assert button("subtle") =~ "min-h-control-height"
      refute button("subtle") =~ "min-h-target-pointer"
    end

    test "the primary action is the accent solid with its own ink" do
      assert button("primary") =~ "bg-accent-solid"
      assert button("primary") =~ "text-on-accent-solid"
    end
  end

  describe "A.9.3. A notice is polite, and only a playback failure interrupts" do
    test "news and an error are said politely, and a playback failure as an alert" do
      assert notice(:info) =~ ~s|role="status"|
      assert notice(:error) =~ ~s|role="status"|
      assert notice(:playback) =~ ~s|role="alert"|
    end

    test "an error and a playback failure are both drawn as something gone wrong" do
      for kind <- [:error, :playback] do
        assert notice(kind) =~ "border-status-error"
      end

      refute notice(:info) =~ "border-status-error"
    end
  end

  describe "A.1.4. A template names a role and never a ramp step" do
    test "no component reaches past the semantic tier" do
      rendered = Enum.map_join(~w(bare subtle strong solid), " ", &button/1)

      for step <- ~w(01 02 03 04 05 06 07 08 09 10 11 12) do
        refute rendered =~ "grey-#{step}", "a component reaches base.grey.#{step} directly"
      end
    end
  end

  describe "A table says which column its rows run by" do
    test "a sorted column says so and links to its other order, and a plain one does neither" do
      assigns = %{rows: [%{name: "Home", took: 3}], __changed__: nil}

      drawn =
        ~H"""
        <CoreComponents.table id="figures" rows={@rows}>
          <:col :let={row} label="Name">{row.name}</:col>
          <:col :let={row} label="Took" key="took" sorted={:desc} sort="/figures?way=asc" end>
            {row.took}
          </:col>
        </CoreComponents.table>
        """
        |> rendered_to_string()

      assert [name, took] = Regex.scan(~r/<th\b.*?<\/th>/s, drawn) |> List.flatten()
      assert name =~ "text-start"
      refute name =~ "aria-sort" or name =~ "<a"
      assert took =~ ~s|aria-sort="descending"| and took =~ "text-end"
      assert took =~ ~s|id="figures-by-took"| and took =~ "/figures?way=asc"
    end
  end

  defp button(variant) do
    assigns = %{variant: variant, __changed__: nil}

    ~H"""
    <CoreComponents.button variant={@variant}>Go</CoreComponents.button>
    """
    |> rendered_to_string()
  end

  defp notice(kind) do
    assigns = %{kind: kind, __changed__: nil}

    ~H"""
    <CoreComponents.flash kind={@kind} flash={%{}}>Something to say</CoreComponents.flash>
    """
    |> rendered_to_string()
  end
end
