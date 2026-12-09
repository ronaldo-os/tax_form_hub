# frozen_string_literal: true

class DashboardsController < ApplicationController
  include HttpCaching

  before_action :authenticate_user!
  before_action :disable_cache_headers, only: [:index, :analytics_data]

  def index
    @time_frame = params[:time_frame].presence || "this_month"
    @currency = params[:currency].presence || current_user.currency.presence || "PHP"
    @dashboard_data = get_dashboard_metrics(@time_frame, @currency)
    @onboarding_checklist = build_onboarding_checklist

    respond_to do |format|
      format.html
      format.json { render json: @dashboard_data }
    end
  end

  def analytics_data
    time_frame = params[:time_frame].presence || "this_month"
    currency = params[:currency].presence || current_user.currency.presence || "PHP"
    data = get_dashboard_metrics(time_frame, currency)
    render json: data
  end

  private

  def build_onboarding_checklist
    primary_company = current_user.company || current_user.companies.first

    company_profile_completed = if primary_company.present?
      profile_fields = [
        primary_company.industry,
        primary_company.ownership,
        primary_company.address,
        primary_company.registration_address,
        primary_company.phone,
        primary_company.email_address,
        primary_company.tax_id_number,
        primary_company.country,
        primary_company.website,
        primary_company.description
      ]
      profile_fields.any?(&:present?) || primary_company.profile_image.attached?
    else
      false
    end

    branch_location_completed = current_user.locations.exists?
    connect_partner_completed = current_user.approved_networks.exists?
    first_invoice_completed = current_user.invoices.exists?

    steps = [
      {
        key: "company_profile",
        title: "Set up company profile",
        description: "Add your business details, TIN, contact info, or company logo.",
        icon: "fa-building",
        cta: "Set Up Profile",
        path: primary_company.present? ? companies_path : new_company_path,
        completed: company_profile_completed
      },
      {
        key: "branch_location",
        title: "Add branch location",
        description: "Add your main office or branch address for invoices and billing.",
        icon: "fa-location-dot",
        cta: "Add Location",
        path: locations_path,
        completed: branch_location_completed
      },
      {
        key: "connect_partner",
        title: "Connect partner",
        description: "Search and connect with customers or suppliers in your network.",
        icon: "fa-handshake",
        cta: "Connect Partner",
        path: networks_path,
        completed: connect_partner_completed
      },
      {
        key: "first_invoice",
        title: "Create first invoice",
        description: "Generate and send your first sales invoice or quote.",
        icon: "fa-file-invoice-dollar",
        cta: "Create Invoice",
        path: new_invoice_path,
        completed: first_invoice_completed
      }
    ]

    completed_count = steps.count { |step| step[:completed] }
    total_count = steps.size
    next_step = steps.find { |step| !step[:completed] }

    {
      show: completed_count < total_count,
      completed_count: completed_count,
      total_count: total_count,
      progress_percent: ((completed_count.to_f / total_count) * 100).round,
      next_step_key: next_step&.dig(:key),
      steps: steps
    }
  end

  def get_dashboard_metrics(time_frame, currency)
    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq
    inv_updated = current_user.invoices.maximum(:updated_at)&.utc&.to_fs(:usec)
    tax_updated = current_user.tax_submissions.maximum(:updated_at)&.utc&.to_fs(:usec)

    cache_key = [
      "user_dashboard_metrics",
      current_user.id,
      time_frame,
      currency,
      params[:start_date],
      params[:end_date],
      inv_updated,
      tax_updated
    ]

    Rails.cache.fetch(cache_key, expires_in: 15.minutes) do
      calculate_dashboard_metrics(time_frame, currency)
    end
  end

  def calculate_dashboard_metrics(time_frame, selected_currency)
    range, prev_range, range_label = resolve_time_range(time_frame, params[:start_date], params[:end_date])

    user_currency = current_user.currency.presence || "PHP"
    target_currency = (selected_currency.present? && selected_currency != "all") ? selected_currency : user_currency

    # Company IDs associated with the current user
    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq

    # Invoices base scope (excluding quotes unless specified)
    base_invoices = current_user.invoices
                                .includes(:recipient_company, :sale_from)
                                .where(invoice_category: ["standard", "credit_note"])
                                .where(archived: [false, nil])

    # Current period and previous period scopes
    current_invoices = base_invoices.where(issue_date: range)
    prev_invoices = base_invoices.where(issue_date: prev_range)

    # 1. SALES / REVENUE METRICS
    sales_current = current_invoices.where(invoice_type: "sale")
    sales_prev = prev_invoices.where(invoice_type: "sale")
    sales_status_counts = aggregate_status_counts(sales_current)

    sales_approved_or_paid = sales_current.where(status: ["approved", "paid", "partially_paid"])
    total_sales_revenue = sum_invoice_totals(sales_approved_or_paid, target_currency)
    prev_sales_revenue = sum_invoice_totals(sales_prev.where(status: ["approved", "paid", "partially_paid"]), target_currency)
    sales_revenue_growth = calculate_percentage_change(total_sales_revenue, prev_sales_revenue)

    paid_sales_scope = sales_current.where(status: "paid")
    paid_sales_revenue = sum_invoice_totals(paid_sales_scope, target_currency)
    paid_sales_count = sales_status_counts[:paid]
    approved_sales_count = sales_status_counts[:approved]
    total_sales_count = sales_status_counts[:total]
    pending_sales_count = sales_status_counts[:sent] + sales_status_counts[:pending] + sales_status_counts[:draft]

    # Receivables (Outstanding unpaid sales)
    unpaid_sales_scope = base_invoices.where(invoice_type: "sale", status: ["sent", "pending", "approved", "partially_paid"])
    total_receivables = sum_invoice_totals(unpaid_sales_scope, target_currency)
    receivables_count = unpaid_sales_scope.count

    avg_sale_invoice_value = (paid_sales_count + approved_sales_count).positive? ? (total_sales_revenue / (paid_sales_count + approved_sales_count)).round(2) : 0.0
    sales_collection_rate = (paid_sales_revenue + total_receivables).positive? ? ((paid_sales_revenue / (paid_sales_revenue + total_receivables)) * 100).round(1) : 100.0

    # 2. PURCHASES / EXPENSES METRICS
    purchases_current = current_invoices.where(invoice_type: "purchase")
    purchases_prev = prev_invoices.where(invoice_type: "purchase")
    purchases_status_counts = aggregate_status_counts(purchases_current)

    purchases_approved_or_paid = purchases_current.where(status: ["approved", "paid", "partially_paid"])
    total_purchases_expense = sum_invoice_totals(purchases_approved_or_paid, target_currency)
    prev_purchases_expense = sum_invoice_totals(purchases_prev.where(status: ["approved", "paid", "partially_paid"]), target_currency)
    purchases_growth = calculate_percentage_change(total_purchases_expense, prev_purchases_expense)

    paid_purchases_scope = purchases_current.where(status: "paid")
    paid_purchases_expense = sum_invoice_totals(paid_purchases_scope, target_currency)
    paid_purchases_count = purchases_status_counts[:paid]
    approved_purchases_count = purchases_status_counts[:approved]
    total_purchases_count = purchases_status_counts[:total]
    pending_purchases_count = purchases_status_counts[:sent] + purchases_status_counts[:pending] + purchases_status_counts[:draft]

    # Payables (Outstanding unpaid purchases)
    unpaid_purchases_scope = base_invoices.where(invoice_type: "purchase", status: ["sent", "pending", "approved", "partially_paid"])
    total_payables = sum_invoice_totals(unpaid_purchases_scope, target_currency)
    payables_count = unpaid_purchases_scope.count

    avg_purchase_bill_value = (paid_purchases_count + approved_purchases_count).positive? ? (total_purchases_expense / (paid_purchases_count + approved_purchases_count)).round(2) : 0.0
    purchases_settlement_rate = (paid_purchases_expense + total_payables).positive? ? ((paid_purchases_expense / (paid_purchases_expense + total_payables)) * 100).round(1) : 100.0

    # 3. NET OPERATING CASH FLOW & MARGIN
    net_operating_income = (total_sales_revenue - total_purchases_expense).round(2)
    prev_net_income = (prev_sales_revenue - prev_purchases_expense).round(2)
    net_income_growth = calculate_percentage_change(net_operating_income, prev_net_income)
    net_cash_flow = (paid_sales_revenue - paid_purchases_expense).round(2)
    profit_margin = total_sales_revenue.positive? ? ((net_operating_income / total_sales_revenue) * 100).round(1) : 0.0
    net_working_capital = (total_receivables - total_payables).round(2)

    # 4. SUBSCRIPTIONS & RECURRING REVENUE (MRR / ARR)
    # Only add recurring invoices calculation if the recurring invoices are sent to them (received/purchase recurring invoices),
    # not when they are the one who send it (outgoing sales).
    all_parents = current_user.invoices
                              .includes(:recurring_sub_invoices)
                              .where(recurring_parent_invoice_id: nil)
                              .where(archived: [false, nil])
                              .where(invoice_type: "purchase")
                              .where(status: ["sent", "pending", "approved", "paid"])

    subscription_contracts = all_parents.select(&:subscription_contract?)
    
    active_subscriptions_count = 0
    total_mrr = 0.0

    subscription_contracts.each do |invoice|
      if invoice.line_items_data.is_a?(Array)
        invoice.line_items_data.each_with_index do |item, idx|
          if item.is_a?(Hash) && item['optional_fields'].is_a?(Hash) && item['optional_fields'].keys.any? { |k| k.to_s.start_with?('subscription') }
            wrapper = SubscriptionItemWrapper.new(invoice, item, idx)
            if wrapper.subscription_active?
              active_subscriptions_count += 1
              cycle = invoice.extract_subscription_field(item, 'billing_cycle') || 'monthly'
              inv_currency = invoice.currency.presence || "PHP"
              item_total = CurrencyConverter.convert(wrapper.total_amount, from: inv_currency, to: target_currency)
              mrr_val = case cycle.downcase
                        when 'monthly' then item_total
                        when 'yearly', 'annual' then item_total / 12.0
                        when 'quarterly' then item_total / 3.0
                        when 'weekly' then item_total * 4.33
                        else item_total
                        end
              total_mrr += mrr_val
            end
          end
        end
      end
    end

    total_arr = (total_mrr * 12.0).round(2)
    avg_mrr_per_subscription = active_subscriptions_count.positive? ? (total_mrr / active_subscriptions_count).round(2) : 0.0

    # 5. TAX SUBMISSIONS & FORM 2307 COMPLIANCE METRICS
    tax_scope = current_user.tax_submissions
    tax_total_count = tax_scope.count
    tax_reviewed_count = tax_scope.where(reviewed: true).count
    tax_processed_count = tax_scope.where(processed: true).count
    tax_pending_count = tax_scope.where(reviewed: [false, nil], processed: [false, nil], archived: [false, nil]).count
    tax_compliance_rate = tax_total_count.positive? ? ((tax_processed_count.to_f / tax_total_count) * 100).round(1) : 100.0

    total_tax_sales = sum_invoice_taxes(sales_approved_or_paid, target_currency).round(2)
    total_tax_purchases = sum_invoice_taxes(purchases_approved_or_paid, target_currency).round(2)

    # 6. CREDIT NOTES & ADJUSTMENTS
    credit_notes_scope = current_user.invoices.where(invoice_category: "credit_note", archived: [false, nil]).where(issue_date: range)
    credit_notes_total = sum_invoice_totals(credit_notes_scope, target_currency).round(2)
    credit_notes_count = credit_notes_scope.count

    # 7. CHART DATASETS
    trend_data = build_revenue_expense_trends(base_invoices, time_frame, target_currency)

    top_customers = calculate_top_partners(sales_current, :recipient_company, target_currency)
    top_vendors = calculate_top_partners(purchases_current, :sale_from, target_currency)

    # 8. RECENT ACTIVITIES & URGENT ACTION ITEMS
    recent_invoices = current_user.invoices
                                  .includes(:recipient_company, :sale_from)
                                  .order(created_at: :desc)
                                  .limit(8)

    recent_submissions = tax_scope.includes(:company, :invoice)
                                  .order(created_at: :desc)
                                  .limit(5)

    urgent_actions = build_urgent_action_items(base_invoices, tax_scope)

    # Available Currencies for filtering
    available_currencies = User::SUPPORTED_CURRENCIES.keys

    {
      time_frame: time_frame,
      range_label: range_label,
      currency: target_currency,
      user_currency: user_currency,
      available_currencies: available_currencies,
      kpis: {
        total_sales_revenue: total_sales_revenue.round(2),
        paid_sales_revenue: paid_sales_revenue.round(2),
        sales_revenue_growth: sales_revenue_growth,
        total_sales_count: total_sales_count,
        paid_sales_count: paid_sales_count,
        approved_sales_count: approved_sales_count,
        pending_sales_count: pending_sales_count,
        total_receivables: total_receivables.round(2),
        receivables_count: receivables_count,
        avg_sale_invoice_value: avg_sale_invoice_value,
        sales_collection_rate: sales_collection_rate,

        total_purchases_expense: total_purchases_expense.round(2),
        paid_purchases_expense: paid_purchases_expense.round(2),
        purchases_growth: purchases_growth,
        total_purchases_count: total_purchases_count,
        paid_purchases_count: paid_purchases_count,
        approved_purchases_count: approved_purchases_count,
        pending_purchases_count: pending_purchases_count,
        total_payables: total_payables.round(2),
        payables_count: payables_count,
        avg_purchase_bill_value: avg_purchase_bill_value,
        purchases_settlement_rate: purchases_settlement_rate,

        net_operating_income: net_operating_income,
        net_cash_flow: net_cash_flow,
        net_income_growth: net_income_growth,
        profit_margin: profit_margin,
        net_working_capital: net_working_capital,

        active_subscriptions_count: active_subscriptions_count,
        total_mrr: total_mrr.round(2),
        total_arr: total_arr,
        avg_mrr_per_subscription: avg_mrr_per_subscription,

        tax_total_count: tax_total_count,
        tax_reviewed_count: tax_reviewed_count,
        tax_processed_count: tax_processed_count,
        tax_pending_count: tax_pending_count,
        tax_compliance_rate: tax_compliance_rate,
        total_tax_sales: total_tax_sales,
        total_tax_purchases: total_tax_purchases,

        credit_notes_total: credit_notes_total,
        credit_notes_count: credit_notes_count,

        locations_count: current_user.locations.count,
        networks_count: current_user.approved_networks.count,
        total_counterparties_count: (top_customers.size + top_vendors.size)
      },
      charts: {
        trends: trend_data,
        sales_status: sales_status_counts,
        purchases_status: purchases_status_counts,
        top_customers: top_customers,
        top_vendors: top_vendors,
        tax_compliance: {
          processed: tax_processed_count,
          reviewed: [tax_reviewed_count - tax_processed_count, 0].max,
          pending: tax_pending_count
        }
      },
      recent_invoices: recent_invoices.map { |inv|
        inv_curr = inv.currency.presence || "PHP"
        inv.as_json(
          only: [:id, :invoice_number, :invoice_type, :invoice_category, :status, :currency, :issue_date, :created_at],
          methods: [:grand_total],
          include: {
            recipient_company: { only: [:id, :name] },
            sale_from: { only: [:id, :name] }
          }
        ).merge("converted_grand_total" => CurrencyConverter.convert(inv.grand_total, from: inv_curr, to: target_currency))
      },
      recent_tax_submissions: recent_submissions.as_json(
        only: [:id, :email, :details, :reviewed, :processed, :archived, :created_at],
        include: {
          company: { only: [:id, :name] },
          invoice: { only: [:id, :invoice_number] }
        }
      ),
      urgent_actions: urgent_actions
    }
  end

  def resolve_time_range(time_frame, custom_start = nil, custom_end = nil)
    now = Time.current
    case time_frame
    when "7d"
      range = 6.days.ago.beginning_of_day..now.end_of_day
      prev_range = 13.days.ago.beginning_of_day..7.days.ago.end_of_day
      [range, prev_range, "Last 7 Days"]
    when "30d"
      range = 29.days.ago.beginning_of_day..now.end_of_day
      prev_range = 59.days.ago.beginning_of_day..30.days.ago.end_of_day
      [range, prev_range, "Last 30 Days"]
    when "last_month"
      range = 1.month.ago.beginning_of_month..1.month.ago.end_of_month
      prev_range = 2.months.ago.beginning_of_month..2.months.ago.end_of_month
      [range, prev_range, "Last Month (#{1.month.ago.strftime('%B %Y')})"]
    when "this_quarter"
      range = now.beginning_of_quarter..now.end_of_quarter
      prev_range = 1.quarter.ago.beginning_of_quarter..1.quarter.ago.end_of_quarter
      [range, prev_range, "This Quarter (Q#{(now.month - 1) / 3 + 1} #{now.year})"]
    when "ytd"
      range = now.beginning_of_year..now.end_of_day
      prev_range = 1.year.ago.beginning_of_year..1.year.ago.end_of_day
      [range, prev_range, "Year to Date (#{now.year})"]
    when "all_time"
      range = 10.years.ago.beginning_of_day..now.end_of_day
      prev_range = 20.years.ago.beginning_of_day..10.years.ago.end_of_day
      [range, prev_range, "All Time"]
    when "custom"
      start_d = Date.parse(custom_start).beginning_of_day rescue 30.days.ago.beginning_of_day
      end_d = Date.parse(custom_end).end_of_day rescue now.end_of_day
      duration = (end_d - start_d)
      prev_range = (start_d - duration)..(start_d - 1.second)
      [start_d..end_d, prev_range, "Custom (#{start_d.strftime('%b %d')} - #{end_d.strftime('%b %d, %Y')})"]
    else # "this_month" default
      range = now.beginning_of_month..now.end_of_month
      prev_range = 1.month.ago.beginning_of_month..1.month.ago.end_of_month
      [range, prev_range, "This Month (#{now.strftime('%B %Y')})"]
    end
  end

  def sum_invoice_totals(invoices_relation, target_currency = "PHP")
    invoices_relation.pluck(:currency, :total).sum do |inv_currency, total_hash|
      gt = total_hash.is_a?(Hash) ? total_hash["grand_total"].to_s.delete(',').to_f : 0.0
      curr = inv_currency.presence || "PHP"
      CurrencyConverter.convert(gt, from: curr, to: target_currency)
    end
  end

  def sum_invoice_taxes(invoices_relation, target_currency = "PHP")
    invoices_relation.pluck(:currency, :total).sum do |inv_currency, total_hash|
      tax = total_hash.is_a?(Hash) ? (total_hash["tax_amount"].presence || total_hash["tax"].presence || 0) : 0
      tax_amount = tax.to_s.delete(',').to_f
      curr = inv_currency.presence || "PHP"
      CurrencyConverter.convert(tax_amount, from: curr, to: target_currency)
    end
  end

  def calculate_percentage_change(current_val, previous_val)
    return 0.0 if previous_val.zero? && current_val.zero?
    return 100.0 if previous_val.zero? && current_val.positive?
    return -100.0 if previous_val.positive? && current_val.zero?

    (((current_val - previous_val).to_f / previous_val) * 100).round(1)
  end

  def aggregate_status_counts(invoices_relation)
    raw_counts = invoices_relation.group(:status).count
    counts = {
      paid: raw_counts["paid"].to_i,
      partially_paid: raw_counts["partially_paid"].to_i,
      approved: raw_counts["approved"].to_i,
      sent: raw_counts["sent"].to_i,
      pending: raw_counts["pending"].to_i,
      draft: raw_counts["draft"].to_i,
      rejected: raw_counts["rejected"].to_i
    }
    counts[:total] = counts.values.sum
    counts
  end

  def build_revenue_expense_trends(relation, time_frame, target_currency = "PHP")
    labels = []
    revenue_series = []
    expense_series = []
    net_flow_series = []

    case time_frame
    when "7d"
      7.times.reverse_each do |i|
        day_start = i.days.ago.beginning_of_day
        day_end = i.days.ago.end_of_day
        labels << day_start.strftime("%a (%b %d)")
        
        day_sales = sum_invoice_totals(relation.where(invoice_type: "sale", status: ["approved", "paid"], issue_date: day_start..day_end), target_currency)
        day_purchases = sum_invoice_totals(relation.where(invoice_type: "purchase", status: ["approved", "paid"], issue_date: day_start..day_end), target_currency)
        
        revenue_series << day_sales.round(2)
        expense_series << day_purchases.round(2)
        net_flow_series << (day_sales - day_purchases).round(2)
      end
    when "30d"
      4.times.reverse_each do |i|
        week_start = (i * 7 + 6).days.ago.beginning_of_day
        week_end = (i * 7).days.ago.end_of_day
        labels << "Week #{4 - i} (#{week_start.strftime('%b %d')})"

        w_sales = sum_invoice_totals(relation.where(invoice_type: "sale", status: ["approved", "paid"], issue_date: week_start..week_end), target_currency)
        w_purchases = sum_invoice_totals(relation.where(invoice_type: "purchase", status: ["approved", "paid"], issue_date: week_start..week_end), target_currency)

        revenue_series << w_sales.round(2)
        expense_series << w_purchases.round(2)
        net_flow_series << (w_sales - w_purchases).round(2)
      end
    else
      # Default 6-month view
      6.times.reverse_each do |i|
        month_start = i.months.ago.beginning_of_month
        month_end = i.months.ago.end_of_month
        labels << month_start.strftime("%b %Y")

        m_sales = sum_invoice_totals(relation.where(invoice_type: "sale", status: ["approved", "paid"], issue_date: month_start..month_end), target_currency)
        m_purchases = sum_invoice_totals(relation.where(invoice_type: "purchase", status: ["approved", "paid"], issue_date: month_start..month_end), target_currency)

        revenue_series << m_sales.round(2)
        expense_series << m_purchases.round(2)
        net_flow_series << (m_sales - m_purchases).round(2)
      end
    end

    {
      labels: labels,
      revenue: revenue_series,
      expenses: expense_series,
      net_flow: net_flow_series
    }
  end

  def calculate_top_partners(relation, association_name, target_currency = "PHP")
    grouped = {}
    relation.includes(association_name).where(status: ["approved", "paid", "partially_paid"]).find_each do |invoice|
      partner = invoice.send(association_name)
      partner_key = partner ? partner.id : "direct"
      grouped[partner_key] ||= {
        id: partner&.id,
        slug: (partner.is_a?(Company) ? partner.slug.presence || partner.id.to_s : nil),
        name: partner&.name || "Direct Client / Non-Network",
        amount: 0.0
      }
      inv_curr = invoice.currency.presence || "PHP"
      converted = CurrencyConverter.convert(invoice.grand_total, from: inv_curr, to: target_currency)
      grouped[partner_key][:amount] += converted
    end

    top = grouped.values.sort_by { |v| -v[:amount] }.first(5)
    total_amount = top.sum { |v| v[:amount] }

    top.map do |partner_info|
      {
        id: partner_info[:id],
        slug: partner_info[:slug],
        name: partner_info[:name],
        amount: partner_info[:amount].round(2),
        percentage: total_amount.positive? ? ((partner_info[:amount] / total_amount) * 100).round(1) : 0.0
      }
    end
  end

  def build_urgent_action_items(invoices_relation, tax_scope)
    actions = []

    # 1. Invoices pending review/approval
    pending_approval_invoices = invoices_relation.where(status: "pending").count
    if pending_approval_invoices.positive?
      actions << {
        type: "warning",
        icon: "fa-clock",
        title: "#{pending_approval_invoices} Pending #{'Invoice'.pluralize(pending_approval_invoices)}",
        description: "Invoices awaiting payment or partner approval",
        link_text: "Review Invoices",
        link_url: "/invoices"
      }
    end

    # 2. Tax submissions awaiting processing
    pending_tax = tax_scope.where(reviewed: [false, nil], processed: [false, nil], archived: [false, nil]).count
    if pending_tax.positive?
      actions << {
        type: "danger",
        icon: "fa-file-shield",
        title: "#{pending_tax} Tax #{'Submission'.pluralize(pending_tax)} Awaiting Review",
        description: "Form 2307 documents ready for verification",
        link_text: "Open Taxes Hub",
        link_url: "/tax_submissions/home"
      }
    end

    # 3. Draft invoices that can be sent
    drafts = invoices_relation.where(status: "draft").count
    if drafts.positive?
      actions << {
        type: "info",
        icon: "fa-pen-to-square",
        title: "#{drafts} Draft #{'Invoice'.pluralize(drafts)}",
        description: "Unsent draft invoices ready for finalization",
        link_text: "Open Drafts",
        link_url: "/invoices"
      }
    end

    actions
  end
end
