for (const demo of document.querySelectorAll("[data-paper-demo]")) {
  const categories = [...demo.querySelectorAll("[data-demo-category]")];
  const tabs = [...demo.querySelectorAll("[data-paper-category]")];
  const panels = tabs.map(tab => demo.querySelector(`#${tab.getAttribute("aria-controls")}`));
  const count = demo.querySelector("[data-demo-count]");
  let selected = tabs.find(tab => tab.getAttribute("aria-selected") === "true");

  function select(tab) {
    selected = tab;
    tabs.forEach((candidate, index) => {
      const active = candidate === tab;
      candidate.setAttribute("aria-selected", String(active));
      candidate.tabIndex = active ? 0 : -1;
      panels[index].hidden = !active;
    });
  }

  function filter(category) {
    categories.forEach(button => button.setAttribute("aria-pressed", String(button === category)));
    const name = category.dataset.demoCategory;
    tabs.forEach(tab => { tab.hidden = name !== "all" && tab.dataset.paperCategory !== name; });
    const visible = tabs.filter(tab => !tab.hidden);
    count.textContent = visible.length;
    if (selected.hidden) select(visible[0]);
  }

  categories.forEach(category => category.addEventListener("click", () => filter(category)));
  tabs.forEach((tab, index) => {
    panels[index].setAttribute("role", "tabpanel");
    panels[index].setAttribute("aria-labelledby", tab.id);
    tab.addEventListener("click", () => select(tab));
    tab.addEventListener("keydown", event => {
      const visible = tabs.filter(candidate => !candidate.hidden);
      const current = visible.indexOf(tab);
      let next;
      if (event.key === "ArrowDown") next = visible[(current + 1) % visible.length];
      else if (event.key === "ArrowUp") next = visible[(current + visible.length - 1) % visible.length];
      else if (event.key === "Home") next = visible[0];
      else if (event.key === "End") next = visible.at(-1);
      else return;
      event.preventDefault();
      select(next);
      next.focus();
    });
  });

  demo.classList.add("is-interactive");
  demo.querySelectorAll("[data-demo-controls]").forEach(control => { control.hidden = false; });
}
