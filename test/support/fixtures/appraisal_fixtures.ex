defmodule Hris.AppraisalFixtures do
  @moduledoc "Test helpers for Hris.Appraisal (FR-13 Sprint 15)."

  alias Hris.Appraisal
  alias Hris.EmployeesFixtures

  def hr_user, do: EmployeesFixtures.user_with_role_fixture("hr")

  @doc """
  Karyawan + akun aktif terhubung. Mengembalikan %{employee, user}.
  Opsi attrs karyawan: status, supervisor_id, department_id, dst.
  `account: false` membuat karyawan tanpa akun.
  """
  def employee_with_account(attrs \\ %{}, role \\ "karyawan") do
    {account, attrs} = Map.pop(attrs, :account, true)

    user = if account, do: EmployeesFixtures.user_with_role_fixture(role)

    employee =
      EmployeesFixtures.employee_fixture(
        Map.merge(attrs, if(user, do: %{user_id: user.id}, else: %{}))
      )

    %{employee: employee, user: user}
  end

  @doc "Template bawaan ter-seed."
  def template_fixture, do: Appraisal.seed_default_template!()

  @doc "Siklus draf dari template bawaan."
  def cycle_fixture(actor, attrs \\ %{}) do
    template = template_fixture()
    year = Map.get(attrs, "year", 2027)

    attrs =
      Enum.into(attrs, %{
        "name" => "Appraisal #{year}",
        "year" => year,
        "template_id" => template.id,
        "goals_weight" => 40,
        "aspects_weight" => 60
      })

    {:ok, cycle} = Appraisal.create_cycle(actor, attrs)
    cycle
  end

  @doc "Siklus dibuka (snapshot peserta = semua karyawan aktif saat itu)."
  def opened_cycle_fixture(actor, attrs \\ %{}) do
    cycle = cycle_fixture(actor, attrs)
    {:ok, opened} = Appraisal.open_cycle(actor, cycle)
    opened
  end

  def participant_for(cycle, employee) do
    Appraisal.Participant
    |> Hris.Repo.get_by!(cycle_id: cycle.id, employee_id: employee.id)
    |> Hris.Repo.preload([:cycle, :employee, :rater_employee, :goals, :scores])
  end

  def goals_attrs do
    [
      %{"title" => "Kualitas hasil", "target" => "cacat < 2% per bulan", "weight" => 40},
      %{"title" => "Target produksi", "target" => "100% target bulanan", "weight" => 35},
      %{"title" => "Perbaikan proses", "target" => "2 usulan perbaikan", "weight" => 25}
    ]
  end

  @doc "Goals diajukan karyawan lalu disetujui penilai/HR; peserta masuk penilaian diri/atasan."
  def approve_goals!(employee_user, approver_user, participant) do
    {:ok, saved} = Appraisal.save_goals(employee_user, participant, goals_attrs())
    {:ok, submitted} = Appraisal.submit_goals(employee_user, saved)
    {:ok, approved} = Appraisal.decide_goals(approver_user, submitted, "setujui")
    approved
  end

  @doc "Peta nilai semua aspek+goal peserta dengan nilai seragam atau fungsi per jenis."
  def score_attrs(participant, cycle, aspect_value, goal_value \\ nil) do
    goal_value = goal_value || aspect_value
    aspects = Hris.Repo.preload(cycle, :aspects).aspects
    goals = Hris.Repo.preload(participant, :goals).goals

    %{
      "aspects" => Map.new(aspects, &{to_string(&1.id), aspect_value}),
      "goals" => Map.new(goals, &{to_string(&1.id), goal_value}),
      "comment" => "Komentar uji"
    }
  end

  @doc """
  Majukan peserta: goals disetujui -> diri terkirim (bila berakun)
  -> atasan terkirim. Mengembalikan peserta tahap tinjauan_hr.
  """
  def advance_to_review!(%{
        hr: hr,
        employee_user: employee_user,
        rater_user: rater_user,
        participant: participant,
        cycle: cycle,
        aspect_value: aspect_value,
        goal_value: goal_value
      }) do
    approver = rater_user || hr
    participant = approve_goals!(employee_user, approver, participant)

    participant =
      if participant.stage == "penilaian_diri" do
        {:ok, submitted} =
          Appraisal.submit_self_scores(
            employee_user,
            participant,
            score_attrs(participant, cycle, 5, 5)
          )

        submitted
      else
        participant
      end

    {:ok, reviewed} =
      Appraisal.submit_supervisor_scores(
        approver,
        participant,
        score_attrs(participant, cycle, aspect_value, goal_value)
      )

    reviewed
  end
end
