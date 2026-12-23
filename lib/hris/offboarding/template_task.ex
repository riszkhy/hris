defmodule Hris.Offboarding.TemplateTask do
  @moduledoc """
  Tugas template offboarding (FR-16 Sprint 18 §4.1): penanggung
  jawab hr/atasan/karyawan/label bebas, tenggat relatif hari
  terakhir (`effective_on`, -90..90 hari), jenis manual atau kode
  tugas otomatis §6, saringan status karyawan + jenis keluar
  (kosong = semua), penanda sensitif (hanya terlihat/dicentang
  `offboarding.manage`, tidak tampil ke atasan/karyawan).
  Disunting HR kapan pun tanpa mengubah offboarding berjalan
  (snapshot §5.1).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @assignee_kinds ~w(hr atasan karyawan label)
  @kinds ~w(manual account_deactivated employee_deactivated shift_ended
            leave_balance_recorded final_payslip_published paklaring_archived)
  @auto_kinds @kinds -- ["manual"]
  @exit_types ~w(resign kontrak_selesai pensiun phk meninggal)

  schema "offboarding_template_tasks" do
    field :title, :string
    field :description, :string
    field :assignee_kind, :string, default: "hr"
    field :assignee_label, :string
    field :due_offset_days, :integer, default: 0
    field :kind, :string, default: "manual"
    field :applies_to_statuses, {:array, :string}, default: []
    field :applies_to_exit_types, {:array, :string}, default: []
    field :sensitive, :boolean, default: false
    field :sort_order, :integer, default: 0
    field :active, :boolean, default: true

    belongs_to :template, Hris.Offboarding.Template

    timestamps(type: :utc_datetime)
  end

  def assignee_kinds, do: @assignee_kinds
  def kinds, do: @kinds
  def auto_kinds, do: @auto_kinds
  def exit_types, do: @exit_types

  def assignee_kind_label("hr"), do: "HR"
  def assignee_kind_label("atasan"), do: "Atasan langsung"
  def assignee_kind_label("karyawan"), do: "Karyawan sendiri"
  def assignee_kind_label("label"), do: "Pihak lain (label)"
  def assignee_kind_label(other), do: other

  def kind_label("manual"), do: "Manual"
  def kind_label("account_deactivated"), do: "Otomatis — akun HRIS dinonaktifkan"
  def kind_label("employee_deactivated"), do: "Otomatis — data karyawan dinonaktifkan"
  def kind_label("shift_ended"), do: "Otomatis — penugasan shift berakhir"
  def kind_label("leave_balance_recorded"), do: "Otomatis — sisa saldo cuti tercatat"
  def kind_label("final_payslip_published"), do: "Otomatis — slip gaji terakhir terbit"
  def kind_label("paklaring_archived"), do: "Otomatis — paklaring terarsip"
  def kind_label(other), do: other

  def exit_type_label("resign"), do: "Resign / mengundurkan diri"
  def exit_type_label("kontrak_selesai"), do: "Kontrak selesai"
  def exit_type_label("pensiun"), do: "Pensiun"
  def exit_type_label("phk"), do: "PHK"
  def exit_type_label("meninggal"), do: "Meninggal dunia"
  def exit_type_label(other), do: other

  @doc "True bila tugas berlaku untuk status + jenis keluar ini (kosong = semua)."
  def applies_to?(%__MODULE__{} = task, status, exit_type) do
    (task.applies_to_statuses == [] or status in task.applies_to_statuses) and
      (task.applies_to_exit_types == [] or exit_type in task.applies_to_exit_types)
  end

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
      :applies_to_exit_types,
      :sensitive,
      :sort_order,
      :active
    ])
    |> normalize_label()
    |> normalize_list(:applies_to_statuses)
    |> normalize_list(:applies_to_exit_types)
    |> validate_required([:title, :assignee_kind, :kind])
    |> validate_length(:title, max: 150)
    |> validate_length(:assignee_label, max: 100)
    |> validate_inclusion(:assignee_kind, @assignee_kinds)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:due_offset_days,
      greater_than_or_equal_to: -90,
      less_than_or_equal_to: 90
    )
    |> validate_label_required()
    |> validate_subset(:applies_to_statuses, Hris.Employees.Employee.statuses())
    |> validate_subset(:applies_to_exit_types, @exit_types)
    |> validate_sensitive_assignee()
    |> assoc_constraint(:template)
    |> check_constraint(:assignee_kind, name: :offboarding_template_tasks_assignee_valid)
    |> check_constraint(:kind, name: :offboarding_template_tasks_kind_valid)
    |> check_constraint(:due_offset_days, name: :offboarding_template_tasks_offset_range)
    |> check_constraint(:applies_to_statuses,
      name: :offboarding_template_tasks_statuses_valid
    )
    |> check_constraint(:applies_to_exit_types,
      name: :offboarding_template_tasks_exit_types_valid
    )
    |> check_constraint(:sensitive, name: :offboarding_template_tasks_sensitive_hr)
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

  defp normalize_list(changeset, field) do
    values =
      changeset
      |> get_field(field)
      |> List.wrap()
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    put_change(changeset, field, values)
  end

  defp validate_label_required(changeset) do
    if get_field(changeset, :assignee_kind) == "label" and
         get_field(changeset, :assignee_label) in [nil, ""] do
      add_error(changeset, :assignee_label, "wajib diisi untuk penanggung jawab label")
    else
      changeset
    end
  end

  # Tugas sensitif tidak pernah jadi tanggung jawab atasan/karyawan:
  # isinya hanya untuk offboarding.manage (spesifikasi §8).
  defp validate_sensitive_assignee(changeset) do
    if get_field(changeset, :sensitive) and
         get_field(changeset, :assignee_kind) not in ["hr", "label"] do
      add_error(
        changeset,
        :sensitive,
        "tugas sensitif hanya boleh penanggung jawab HR/label"
      )
    else
      changeset
    end
  end
end
