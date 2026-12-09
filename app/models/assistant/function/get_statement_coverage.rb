# frozen_string_literal: true

class Assistant::Function::GetStatementCoverage < Assistant::Function
  include Assistant::Function::StatementVaultSupport

  class << self
    def name
      "get_statement_coverage"
    end

    def description
      <<~INSTRUCTIONS
        Month by month, which statements the family holds for an account in a year:
        `covered`, `mismatched` (balances disagree with the ledger), `missing`,
        `ambiguous` (suggested link not confirmed), `duplicate` (overlapping linked
        statements) or `not_expected` (outside the expected range).

        `covered` means a document exists, not that it agrees: check the month's
        `reconciliation_status` (`matched`, `mismatched`, or `unavailable` when not
        checked) before calling it verified. "No statement on record" is a valid
        answer, and not the same as a zero balance.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      required: [ "account_id" ],
      properties: {
        account_id: {
          type: "string",
          description: "UUID of the account to report coverage for."
        },
        year: {
          type: "integer",
          description: "Calendar year. Defaults to the most recent year with expected statements."
        }
      }
    )
  end

  def call(params = {})
    return not_a_statement_manager unless statement_manager?

    account_id = params["account_id"].to_s
    return error("invalid_account_id", "account_id must be a UUID.") unless valid_uuid?(account_id)

    # accessible_by, not writable_by, is deliberate: this reports which documents
    # exist for an account and writes nothing. Someone with read access to an
    # account is entitled to know which of its statements are on file. Do not
    # "tighten" this to writable_by — that would hide gaps from the people who
    # can see the figures those gaps sit behind.
    account = family.accounts.accessible_by(user).find_by(id: account_id)
    return error("account_not_found", "No accessible account found with that ID.") unless account

    coverage = AccountStatement::Coverage.for_year(account, params["year"])

    {
      success: true,
      account: account_ref(account),
      year: coverage.selected_year,
      available_years: coverage.available_years,
      summary: coverage.summary_counts,
      months: coverage.months.map { |month| month_payload(month) }
    }
  end

  private
    def month_payload(month)
      {
        month: month.date.strftime("%Y-%m"),
        status: month.status,
        # A month is "covered" on document presence alone — an unreconciled
        # statement is not mismatched, so it lands in `covered`. Without this
        # field an agent cannot tell "the ledger agrees" from "nobody checked".
        reconciliation_status: reconciliation_status_for(month),
        statement_ids: month.statements.map(&:id),
        unconfirmed_statement_ids: month.ambiguous_statements.map(&:id)
      }.compact_blank
    end

    def reconciliation_status_for(month)
      return nil if month.statements.empty?

      statuses = month.statements.map(&:reconciliation_status).uniq
      return "mismatched" if statuses.include?("mismatched")
      return "unavailable" if statuses.include?("unavailable")

      "matched"
    end
end
