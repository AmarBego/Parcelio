defmodule Parcelio.DeliveryIntelligence.Assessment do
  @moduledoc "Assessment persistence, the model's output contract, and deterministic alert rules."

  use Ecto.Schema
  alias Parcelio.DeliveryIntelligence.Context

  schema "delivery_assessments" do
    belongs_to :parcel, Parcelio.Tracking.Parcel
    belongs_to :snapshot, Parcelio.Tracking.Snapshot
    belongs_to :request, Parcelio.DeliveryIntelligence.Usage
    field :trigger, :string
    field :source, :string
    field :verdict, :string
    field :reason_codes, :map
    field :summary, :string
    field :explanation, :string
    field :estimate, :map
    field :context, :map
    field :context_hash, :string
    field :period, :string
    field :version, :string
    field :fresh_until, :utc_datetime
    field :outdated_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  @labels %{
    "on_track" => "On track",
    "potential_delay" => "Potential delay",
    "likely_delayed" => "Likely delayed",
    "estimate_missed" => "Estimate missed",
    "uncertain" => "Uncertain",
    "insufficient_data" => "Insufficient information"
  }
  @reasons ~w(normal_progression final_delivery_stage insufficient_transit_time stale_tracking customs_pending
    delivery_stage_not_reached deadline_passed conflicting_information delivery_exception estimate_postponed
    calendar_constraint missing_information)
  @keys ~w(verdict reason_codes summary explanation)
  @warnings ~w(potential_delay likely_delayed estimate_missed uncertain)

  def label(verdict), do: Map.fetch!(@labels, verdict)
  def warning_verdicts, do: @warnings
  def warning?(%{verdict: verdict}), do: verdict in @warnings

  def schema do
    %{
      type: "object",
      additionalProperties: false,
      required: @keys,
      properties: %{
        verdict: %{type: "string", enum: Map.keys(@labels)},
        reason_codes: %{type: "array", items: %{type: "string", enum: @reasons}},
        summary: %{type: "string"},
        explanation: %{type: "string"}
      }
    }
  end

  def local(%Context{} = facts, mode) do
    cond do
      facts.expired? ->
        result(
          "estimate_missed",
          "deadline_passed",
          "The carrier’s estimate has passed.",
          "Tracking has yet to record delivery. The parcel may already have arrived if the carrier’s updates are delayed."
        )

      is_nil(facts.estimate) ->
        result(
          "insufficient_data",
          "missing_information",
          "The carrier has yet to provide a delivery estimate.",
          "Current tracking can show where the parcel stands. An estimate is needed to assess whether it is on schedule."
        )

      not facts.meaningful? ->
        result(
          "insufficient_data",
          "missing_information",
          "There is too little tracking information to assess the estimate.",
          "Tracking provides limited evidence of the parcel’s progress. A new scan may make an assessment possible."
        )

      facts.today? and facts.payload["status"] == "out_for_delivery" and
        facts.payload["delivery_exception"] == false and
        facts.payload["customs_pending"] != true and
        is_integer(facts.last_scan_age) and facts.last_scan_age <= 720 and
        match?([%{"status" => "out_for_delivery"} | _], facts.payload["recent_events"]) and
        facts.payload["last_scan_in_destination_country"] != false and
          (is_nil(facts.distance) or facts.distance <= 50) ->
        result(
          "on_track",
          "final_delivery_stage",
          "The carrier’s estimate still looks plausible.",
          "The carrier recently recorded the parcel as out for delivery. A delivery scan will confirm when it arrives."
        )

      mode == :local ->
        result(
          "uncertain",
          "missing_information",
          "The tracking facts leave the estimate uncertain.",
          "The carrier has recorded shipment progress. The available facts leave the arrival date uncertain."
        )

      true ->
        :ambiguous
    end
  end

  defp result(verdict, code, summary, explanation),
    do: %{
      "verdict" => verdict,
      "reason_codes" => [code],
      "summary" => summary,
      "explanation" => explanation
    }

  def validate(%{} = result, %Context{} = facts) do
    with true <- MapSet.new(Map.keys(result)) == MapSet.new(@keys),
         %{
           "verdict" => verdict,
           "reason_codes" => reasons,
           "summary" => summary,
           "explanation" => text
         } <- result,
         true <- Map.has_key?(@labels, verdict),
         true <- is_list(reasons) and length(reasons) in 1..length(@reasons),
         true <- Enum.all?(reasons, &(&1 in @reasons and supports?(&1, facts))),
         true <- verdict != "estimate_missed" or (facts.expired? and "deadline_passed" in reasons),
         true <- verdict != "on_track" or not facts.expired?,
         true <- plain?(summary, 180, 1..1) and plain?(text, 600, 1..3) do
      {:ok, %{result | "reason_codes" => Enum.uniq(reasons)}}
    else
      _ -> {:error, :invalid_assessment}
    end
  end

  def validate(_, _), do: {:error, :invalid_assessment}

  defp plain?(value, max, sentences) when is_binary(value) do
    String.valid?(value) and value == String.trim(value) and
      byte_size(value) in 1..max and
      not Regex.match?(~r/[<>\x00-\x1f\x7f`]|https?:\/\/|\d\s*%/u, value) and
      length(Regex.split(~r/[.!?]+\s+/u, value, trim: true)) in sentences
  end

  defp plain?(_, _, _), do: false

  defp supports?("deadline_passed", facts), do: facts.expired?
  defp supports?("customs_pending", facts), do: facts.payload["customs_pending"] == true
  defp supports?("delivery_exception", facts), do: facts.payload["delivery_exception"] == true
  defp supports?("estimate_postponed", facts), do: facts.payload["estimate_postponements"] > 0
  defp supports?("calendar_constraint", facts), do: is_map(facts.payload["delivery_calendar"])

  defp supports?("final_delivery_stage", facts),
    do: facts.payload["status"] in ~w(out_for_delivery ready_for_pickup)

  defp supports?("delivery_stage_not_reached", facts),
    do: facts.payload["status"] in ~w(registered accepted in_transit customs)

  defp supports?("stale_tracking", facts),
    do: is_integer(facts.last_scan_age) or is_integer(facts.payload["tracking_data_age_minutes"])

  defp supports?("insufficient_transit_time", facts),
    do:
      is_integer(facts.distance) and is_integer(facts.last_scan_age) and
        is_integer(facts.minutes_remaining)

  defp supports?("normal_progression", facts), do: facts.meaningful?
  defp supports?(_, _), do: true

  def alert?(previous, current) do
    case {previous && previous.verdict, current.verdict} do
      {verdict, verdict} -> previous.estimate != current.estimate and verdict == "estimate_missed"
      {_, "estimate_missed"} -> true
      {_, "likely_delayed"} -> true
      {"on_track", "potential_delay"} -> true
      {previous, "on_track"} when previous in ~w(likely_delayed potential_delay) -> true
      _ -> false
    end
  end
end
