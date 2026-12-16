document.querySelectorAll("[data-submit-on-change]").forEach((select) => {
  select.addEventListener("change", () => select.form.requestSubmit());
});

document.querySelectorAll("form[data-confirm]").forEach((form) => {
  form.addEventListener("submit", (event) => {
    if (!window.confirm(form.dataset.confirm)) event.preventDefault();
  });
});

// CSP 禁止内联 style：条形图宽度由 data-width 在这里落盘。
document.querySelectorAll("[data-width]").forEach((bar) => {
  bar.style.width = `${Math.max(0, Math.min(100, Number(bar.dataset.width) || 0))}%`;
});

// 选了证明材料但尚未保存时，阻止直接提交审核，避免文件被丢弃。
const evidenceInput = document.querySelector("[data-evidence-input]");
const submitReview = document.querySelector("[data-submit-review]");
const uploadHint = document.querySelector("[data-upload-hint]");
if (evidenceInput && submitReview) {
  const syncSubmitReview = () => {
    const pending = evidenceInput.files.length > 0;
    submitReview.disabled = pending || submitReview.dataset.originallyDisabled === "1";
    if (uploadHint) uploadHint.hidden = !pending;
  };
  evidenceInput.addEventListener("change", syncSubmitReview);
  syncSubmitReview();
}

// 论文项目才显示结构化论文字段；志愿项目才显示时长字段并隐藏申报分；隐藏时禁用输入，避免误带字段。
const projectSelect = document.querySelector("select[name=project_id]");
const paperFields = document.querySelector("[data-paper-fields]");
const volunteerFields = document.querySelector("[data-volunteer-fields]");
const claimedField = document.querySelector("[data-claimed-field]");
if (projectSelect && paperFields) {
  const syncRuleFields = () => {
    const option = projectSelect.selectedOptions[0];
    const ruleKey = option ? option.dataset.ruleKey : "";
    const isPaper = ruleKey === "paper";
    const isVolunteer = ruleKey === "volunteer";
    paperFields.hidden = !isPaper;
    paperFields.querySelectorAll("input, select").forEach((field) => { field.disabled = !isPaper; });
    if (volunteerFields) {
      volunteerFields.hidden = !isVolunteer;
      volunteerFields.querySelectorAll("input, select").forEach((field) => { field.disabled = !isVolunteer; });
    }
    if (claimedField) {
      claimedField.hidden = isVolunteer;
      claimedField.querySelectorAll("input").forEach((field) => { field.disabled = isVolunteer; });
    }
  };
  projectSelect.addEventListener("change", syncRuleFields);
  syncRuleFields();
}

// 辅导员与院系终审为全系范围，不绑定班级；班级字段仅班级工作小组初审可见。
const staffRole = document.querySelector("select[name=role]");
const classBinding = document.querySelector("[data-class-binding]");
if (staffRole && classBinding) {
  const syncClassBinding = () => {
    const isInitial = staffRole.value === "initial";
    classBinding.hidden = !isInitial;
    classBinding.querySelector("select").disabled = !isInitial;
  };
  staffRole.addEventListener("change", syncClassBinding);
  syncClassBinding();
}