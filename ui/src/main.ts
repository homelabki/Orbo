import { mount } from 'svelte';
import { isDemo } from '$api';
import App from './App.svelte';
import './app.css';

const target = document.getElementById('app');
if (!target) throw new Error('#app not found');

// The demo build runs on the mock backend; the shell shows the "Demo, no real router" banner (#10).
if (isDemo) document.documentElement.dataset.demo = 'true';

export default mount(App, { target });
