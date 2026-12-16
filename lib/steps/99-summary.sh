# shellcheck shell=bash
# Final summary and follow-up notes collected by the steps.

SUMMARY_NOTES=()

# note TEXT: show TEXT in the summary at the end of the run.
note() { SUMMARY_NOTES+=("$1"); }

print_summary() {
    local n
    step "Done"
    if is_dry_run; then
        info "Dry run finished. Nothing was changed."
    else
        info "Log: $LOG_FILE"
    fi
    for n in "${SUMMARY_NOTES[@]}"; do
        info "- $n"
    done
}
