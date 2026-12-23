defmodule Hris.SafetyFixtures do
  @moduledoc "Test helpers for Hris.Safety (FR-19 Sprint 21 K3)."

  alias Hris.{Attendance, Safety}
  alias Hris.EmployeesFixtures

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc "Karyawan + akun aktif terhubung. Mengembalikan %{employee, user}."
  def employee_with_account(attrs \\ %{}, role \\ "karyawan") do
    {account, attrs} = Map.pop(attrs, :account, true)
    user = if account, do: EmployeesFixtures.user_with_role_fixture(role)

    employee =
      EmployeesFixtures.employee_fixture(
        Map.merge(attrs, if(user, do: %{user_id: user.id}, else: %{}))
      )

    %{employee: employee, user: user}
  end

  def png_file(filename \\ "foto-k3.png") do
    %{
      binary: <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>> <> "png-k3-uji",
      content_type: "image/png",
      filename: filename
    }
  end

  @doc "Laporan K3 lewat konteks. Attrs string-key menimpa bawaan."
  def report_fixture(actor, attrs \\ %{}, files \\ []) do
    defaults = %{
      "kind" => "near_miss",
      "occurred_at" => Attendance.utc_now(),
      "area" => "Line produksi #{System.unique_integer([:positive])}",
      "description" => "Kejadian uji K3."
    }

    {:ok, report} = Safety.create_report(actor, Map.merge(defaults, attrs), files)
    report
  end

  @doc "Laporan sudah ditriase (severity mengikuti jenis)."
  def triaged_fixture(hr, actor, attrs \\ %{}, triage_attrs \\ %{}) do
    report = report_fixture(actor, attrs)

    severity =
      case report.kind do
        kind when kind in ["insiden_cedera", "insiden_kerusakan"] -> "sedang"
        _ -> "potensial_berat"
      end

    {:ok, report} =
      Safety.triage(
        hr,
        report,
        Map.merge(%{"severity" => severity, "investigator_user_id" => hr.id}, triage_attrs)
      )

    report
  end

  @doc "Laporan sampai tindakan korektif (investigasi selesai akar mesin)."
  def capa_stage_fixture(hr, actor, attrs \\ %{}) do
    report = triaged_fixture(hr, actor, attrs)
    {:ok, report} = Safety.start_investigation(hr, report)

    {:ok, report} =
      Safety.save_investigation(
        hr,
        report,
        %{
          "chronology" => "Kronologi uji.",
          "root_causes" => ["mesin_alat"],
          "primary_root_cause" => "mesin_alat",
          "conclusion" => "Kesimpulan uji."
        },
        complete: true
      )

    report
  end

  def capa_fixture(hr, report, assignee_employee, attrs \\ %{}) do
    defaults = %{
      "description" => "Perbaiki guard mesin #{System.unique_integer([:positive])}",
      "kind" => "korektif",
      "assignee_employee_id" => assignee_employee.id,
      "due_on" => Date.add(Attendance.jakarta_today(), 7)
    }

    {:ok, report} = Safety.add_capa(hr, report, Map.merge(defaults, attrs))
    List.last(report.corrective_actions)
  end
end
