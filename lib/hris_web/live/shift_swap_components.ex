defmodule HrisWeb.ShiftSwapComponents do
  @moduledoc """
  Komponen layar tukar shift (FR-18 Sprint 20): badge status
  nowrap, kartu pengajuan mobile, peringatan, garis waktu
  riwayat. Pola rapihan onboarding: strip ringkasan di halaman,
  kartu ringkas anti-overflow 390px, empty state jelas.
  """
  use Phoenix.Component

  alias Hris.ShiftSwaps
  alias Hris.ShiftSwaps.{History, Request}

  attr :status, :string, required: true

  def swap_status_badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm whitespace-nowrap",
      status_class(@status)
    ]}>
      {Request.status_label(@status)}
    </span>
    """
  end

  defp status_class("disetujui"), do: "badge-success"
  defp status_class("selesai"), do: "badge-ghost"
  defp status_class("tawaran_terbuka"), do: "badge-info"

  defp status_class(status) when status in ["menunggu_rekan", "menunggu_atasan"],
    do: "badge-warning"

  defp status_class(status) when status in ["ditolak_rekan", "ditolak_atasan"], do: "badge-error"
  defp status_class(_status), do: "badge-ghost"

  attr :request, :map, required: true
  attr :show_reason, :boolean, default: false

  @doc "Isi kartu pengajuan (tanpa tombol aksi; aksi di halaman)."
  def swap_summary(assigns) do
    ~H"""
    <div class="space-y-1">
      <div class="flex flex-wrap items-center justify-between gap-x-3 gap-y-2">
        <span class="min-w-0 font-semibold break-words">
          {party_line(@request)}
        </span>
        <.swap_status_badge status={@request.status} />
      </div>
      <p class="text-sm leading-relaxed text-base-content/70 break-words">
        {Request.kind_label(@request.kind)} · {Request.mode_label(@request.mode)} · {ShiftSwaps.summary_text(
          @request
        )}
      </p>
      <p
        :if={@request.mode == "tawaran" and @request.status == "tawaran_terbuka"}
        class="text-sm text-base-content/70"
      >
        Bentuk diterima: {Enum.map_join(@request.accepted_kinds, ", ", &Request.kind_label/1)}
      </p>
      <p class="text-xs text-base-content/60">
        Departemen {department_name(@request)} · diajukan {format_datetime(@request.inserted_at)}
        <span :if={@request.status in ["tawaran_terbuka", "menunggu_rekan", "menunggu_atasan"]}>
          · batas persetujuan {format_datetime(@request.expires_at)} WIB
        </span>
      </p>
      <p :if={@show_reason and @request.reason} class="text-sm break-words">
        Alasan: {@request.reason}
      </p>
      <p :if={@request.counterpart_rejection_reason} class="text-sm text-error break-words">
        Alasan penolakan rekan: {@request.counterpart_rejection_reason}
      </p>
      <p
        :for={slot <- Request.approver_slots(@request)}
        :if={slot.rejection_reason}
        class="text-sm text-error break-words"
      >
        Alasan penolakan penilai: {slot.rejection_reason}
      </p>
      <p :if={@request.cancellation_reason} class="text-sm break-words">
        Alasan pembatalan: {@request.cancellation_reason}
      </p>
      <p :if={@request.status == "kedaluwarsa"} class="text-sm text-base-content/70">
        Kedaluwarsa: {@request.expired_reason || "batas waktu"}
      </p>
    </div>
    """
  end

  defp party_line(request) do
    requester = request.requester && request.requester.name

    case request.counterpart do
      nil -> "#{requester} — tawaran terbuka"
      counterpart -> "#{requester} ↔ #{counterpart.name}"
    end
  end

  defp department_name(request) do
    (request.requester && request.requester.department && request.requester.department.name) ||
      "tanpa departemen"
  end

  attr :warnings, :list, default: []

  def swap_warnings(assigns) do
    ~H"""
    <div :if={@warnings != []} class="alert alert-warning items-start">
      <div>
        <p class="font-semibold">Peringatan (perlu konfirmasi atasan)</p>
        <ul class="list-disc ps-5 text-sm">
          <li :for={warning <- @warnings}>{warning["message"]}</li>
        </ul>
      </div>
    </div>
    """
  end

  attr :request, :map, required: true

  @doc "Penilai + keputusan masing-masing slot."
  def swap_approvers(assigns) do
    ~H"""
    <div :if={Request.approver_slots(@request) != []} class="space-y-1 text-sm">
      <p class="font-semibold">Penilai</p>
      <p :for={slot <- Request.approver_slots(@request)} class="break-words">
        {approver_name(@request, slot)} —
        <span class="whitespace-nowrap">{decision_label(slot.decision)}</span>
        <span :if={slot.warnings_confirmed} class="badge badge-ghost badge-sm whitespace-nowrap">
          peringatan dikonfirmasi
        </span>
      </p>
    </div>
    """
  end

  defp approver_name(_request, %{is_hr: true}), do: "HR (tanpa atasan/konflik)"

  defp approver_name(request, %{slot: 1}) do
    (request.approver1_employee && request.approver1_employee.name) || "Atasan"
  end

  defp approver_name(request, %{slot: 2}) do
    (request.approver2_employee && request.approver2_employee.name) || "Atasan"
  end

  defp decision_label(nil), do: "menunggu"
  defp decision_label("disetujui"), do: "disetujui"
  defp decision_label("ditolak"), do: "ditolak"
  defp decision_label(other), do: other

  attr :entries, :list, default: []

  @doc "Garis waktu status + riwayat transisi."
  def swap_history(assigns) do
    ~H"""
    <div :if={@entries != []} class="space-y-2">
      <p class="font-semibold">Riwayat</p>
      <ol class="space-y-2 border-s-2 border-base-300 ps-4">
        <li :for={entry <- @entries} class="relative text-sm">
          <span class="absolute -start-[1.35rem] top-1 size-2.5 rounded-full bg-primary"></span>
          <p class="break-words">
            <span class="font-medium">{History.action_label(entry.action)}</span>
            <span :if={entry.actor_employee}>oleh {entry.actor_employee.name}</span>
            <span :if={entry.actor_kind == "hr"}>(HR)</span>
            <span :if={entry.actor_kind == "sistem"}>(sistem)</span>
            · {format_datetime(entry.inserted_at)} WIB
          </p>
          <p :if={entry.reason} class="text-base-content/70 break-words">Alasan: {entry.reason}</p>
          <p :if={entry.detail} class="text-base-content/70 break-words">{entry.detail}</p>
        </li>
      </ol>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :message, :string, required: true

  def swap_empty(assigns) do
    ~H"""
    <div
      id={@id}
      class="rounded-box bg-base-100 px-4 py-8 text-center ring-1 ring-dashed ring-base-300"
    >
      <p class="mx-auto max-w-md text-sm leading-relaxed text-base-content/70">{@message}</p>
    </div>
    """
  end

  def format_datetime(nil), do: "-"

  def format_datetime(%DateTime{} = datetime),
    do: Hris.Attendance.format_jakarta_datetime(datetime)
end
