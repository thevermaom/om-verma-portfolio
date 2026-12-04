// Small script for the portfolio website: the footer year and the mobile menu button.

// Find the elements on the page (null if the page doesn't have them).
const menuButton = document.querySelector(".menu-toggle");   // the ☰ button shown on small screens
const navigation = document.querySelector(".navigation");    // the menu with the links
const year = document.querySelector("#current-year");        // <span> in the footer

// Footer: always show the current year (no need to edit the HTML every January).
if (year) {
  year.textContent = String(new Date().getFullYear());
}

if (menuButton && navigation) {
  // Click on ☰ → open the menu if closed, close it if open.
  // aria-expanded tells screen readers whether the menu is open.
  menuButton.addEventListener("click", () => {
    const isExpanded = menuButton.getAttribute("aria-expanded") === "true";
    menuButton.setAttribute("aria-expanded", String(!isExpanded));
    navigation.classList.toggle("is-open", !isExpanded);   // CSS class .is-open makes the menu visible
  });

  // Click on a link inside the menu → close the menu (the page scrolls to that section).
  navigation.addEventListener("click", (event) => {
    if (event.target instanceof HTMLAnchorElement) {
      menuButton.setAttribute("aria-expanded", "false");
      navigation.classList.remove("is-open");
    }
  });
}
