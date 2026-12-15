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

// 论文项目才显示结构化论文字段；隐藏时禁用输入，避免非论文申报误带字段。
const projectSelect = document.querySelector("select[name=project_id]");
const paperFields = document.querySelector("[data-paper-fields]");
if (projectSelect && paperFields) {
  const syncPaperFields = () => {
    const option = projectSelect.selectedOptions[0];
    const isPaper = Boolean(option && option.dataset.ruleKey === "paper");
    paperFields.hidden = !isPaper;
    paperFields.querySelectorAll("input, select").forEach((field) => { field.disabled = !isPaper; });
  };
  projectSelect.addEventListener("change", syncPaperFields);
  syncPaperFields();
}