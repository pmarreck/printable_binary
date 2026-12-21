const map = JSON.parse(document.getElementById('map').textContent);
const app = Elm.Lab.init({node:document.getElementById('work'),flags:map});
registerPrompt(connect(app,map));
