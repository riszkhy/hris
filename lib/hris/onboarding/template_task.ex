defmodule Hris.Onboarding.TemplateTask do
  @moduledoc """
  Tugas template onboarding (FR-15 Sprint 17 §3.1): penanggung
  jawab hr/atasan/karyawan/label bebas, tenggat relatif tanggal
  mulai (-30..180 hari), jenis manual atau kode tugas otomatis,
  saringan status karyawan (kosong = semua). Disunting HR kapan
  pun tanpa mengubah onboarding berjalan (snapshot §4.1).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @assignee_kinds ~w(hr atasan karyawan label)
  @kinds ~w(manual documents_complete account_ready shift_assigned
            mandatory_training_registered)
  @auto_kinds @kinds -- ["manual"]

  schema "onboarding_template_tasks" do
    field :title, :string
    field :description, :string
    field :assignee_kind, :string, default: "hr"
    field :assignee_label, :string
    field :due_offset_days, :integer, default: 0
    field :kind, :string, default: "manual"
    field :applies_to_statuses, {:array, :string}, default: []
    field :sort_order, :integer, default: 0
    field :active, :boolean, default: true

    belongs_to :template, Hris.Onboarding.Template

    timestamps(type: :utc_datetime)
  end

  def assignee_kinds, do: @assignee_kinds
  def kinds, do: @kinds
  def auto_kinds, do: @auto_kinds

  def assignee_kind_label("hr"), do: "HR"
  def assignee_kind_label("atasan"), do: "Atasan langsung"
  def assignee_kind_label("karyawan"), do: "Karyawan sendiri"
  def assignee_kind_label("label"), do: "Pihak lain (label)"
  def assignee_kind_label(other), do: other

  def kind_label("manual"), do: "Manual"
  def kind_label("documents_complete"), do: "Otomatis — dokumen wajib lengkap"
  def kind_label("account_ready"), do: "Otomatis — akun aktif & password diganti"
  def kind_label("shift_assigned"), do: "Otomatis — shift terassign"
  def kind_label("mandatory_training_registered"), do: "Otomatis — terdaftar pelatihan wajib"
  def kind_label(other), do: other

  @doc "True bila tugas berlaku untuk status karyawan ini (kosong = semua)."
  def applies_to?(%__MODULE__{applies_to_statuses: []}, _status), do: true

  def applies_to?(%__MODULE__{applies_to_statuses: statuses}, status),
    do: status in statuses

  def changeset(task, attrs) do
    task
    |> cast(attrs, [
      :title,
      :description,
      :assignee_kind,
      :assignee_label,
      :due_offset_days,
      :kind,
      :applies_to_statuses,
      :sort_order,
      :active
    ])
    |> normalize_label()
    |> normalize_statuses()
    |> validate_required([:title, :assignee_kind, :kind])
    |> validate_length(:title, max: 150)
    |> validate_length(:assignee_label, max: 100)
    |> validate_inclusion(:assignee_kind, @assignee_kinds)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:due_offset_days,
      greater_than_or_equal_to: -30,
      less_than_or_equal_to: 180
    )
    |> validate_label_required()
    |> validate_statuses_subset()
    |> assoc_constraint(:template)
    |> check_constraint(:assignee_kind, name: :onboarding_template_tasks_assignee_valid)
    |> check_constraint(:kind, name: :onboarding_template_tasks_kind_valid)
    |> check_constraint(:due_offset_days, name: :onboarding_template_tasks_offset_range)
    |> check_constraint(:applies_to_statuses, name: :onboarding_template_tasks_statuses_valid)
  end

  defp normalize_label(changeset) do
    if get_field(changeset, :assignee_kind) == "label" do
      case get_field(changeset, :assignee_label) do
        label when is_binary(label) ->
          put_change(changeset, :assignee_label, String.trim(label))

        _ ->
          changeset
      end
    else
      put_change(changeset, :assignee_label, nil)
    end
  end

  defp normalize_statuses(changeset) do
    statuses =
      changeset
      |> get_field(:applies_to_statuses)
      |> List.wrap()
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    put_change(changeset, :applies_to_statuses, statuses)
  end

  defp validate_label_required(changeset) do
    if get_field(changeset, :assignee_kind) == "label" and
         get_field(changeset, :assignee_label) in [nil, ""] do
      add_error(changeset, :assignee_label, "wajib diisi untuk penanggung jawab label")
    else
      changeset
    end
  end

  defp validate_statuses_subset(changeset) do
    statuses = get_field(changeset, :applies_to_statuses) || []

    if Enum.all?(statuses, &(&1 in Hris.Employees.Employee.statuses())) do
      changeset
    else
      add_error(changeset, :applies_to_statuses, "hanya boleh Tetap/Kontrak/Harian")
    end
  end
end
