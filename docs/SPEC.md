
> The original brief. The app it describes is now called Gigvanta (MicroWork up to 1.0.0).

Gigvanta – C++ Application Development
1. Objective
Develop a fully functional application called Gigvanta (originally MicroWork), a platform connecting young people with local short-term jobs, tutoring and freelance opportunities.
The application should look and function like a professional startup product, combining elements of Fiverr, Upwork and LinkedIn.
Do not create a basic console application. Build a polished, interactive desktop application with a modern graphical user interface.
2. Technology stack

* C++20 or C++23
* Qt 6
* Qt Quick and QML for the graphical interface
* CMake for build management
* SQLite for local database storage
* Qt Network for future backend communication
* Qt Test for automated testing
* Cross-platform compatibility with Windows and macOS

All core application logic must be written in C++. Use QML exclusively for interface presentation and animations.
Avoid unnecessary dependencies and external services. The application must be fully functional locally without requiring paid APIs or external accounts.
3. UI and visual design
Create a premium interface inspired by Linear, Stripe, Airbnb and modern desktop applications.
Visual requirements:

* Dark and light modes (dark is the default look)
* Ink background (#111310), surfaces #292D27; light mode background #F5F5EF
* Lime accent (#C5F653) as a fill and indicator colour, with ink text on it
* Space Grotesk headings, Inter body text
* Gigvanta logo: two forward chevrons; wordmark "gigvanta." in lowercase bold

(Updated for the Gigvanta identity; the full brand rules and tokens are in
`docs/superpowers/specs/2026-12-04-gigvanta-brand-design.md`.)
* Smooth transitions and animations
* Rounded job cards
* Collapsible navigation sidebar
* Modern custom window styling
* Responsive layouts when resizing the window
* Consistent spacing and visual hierarchy
* Professional vector icons
* Subtle hover effects

Avoid outdated Qt widget aesthetics, excessive gradients, generic templates and unnecessary visual clutter.
4. Navigation
Create a sidebar containing:

* Home
* Find Work
* Post a Job
* My Applications
* Saved Jobs
* Messages
* Profile
* Settings

Include a search bar, notification centre and user profile menu in the top navigation.
5. Home dashboard
Create an attractive dashboard featuring:

* Personalised welcome message
* Recommended jobs
* Popular categories
* Recently published opportunities
* Upcoming jobs
* Application statistics
* Earnings overview
* Quick action buttons

Use custom charts and modern cards where appropriate.
6. Job marketplace
Implement a complete job marketplace with searchable and filterable listings.
Categories:

* Tutoring
* Programming
* Graphic design
* Pet sitting
* Gardening
* Photography
* Event assistance
* Retail assistance
* Social media management
* Freelancing
* Household assistance

Each listing must display:

* Job title
* Description
* Employer name
* Location
* Hourly or fixed payment
* Estimated duration
* Employer rating
* Required skills
* Remote or in-person status
* Apply button
* Save button

Implement functional filters for category, location, payment, duration and experience level.
7. Account system
Implement two account types.
Worker

* Create and edit a profile
* Add skills and experience
* Browse job listings
* Apply for jobs
* Save opportunities
* Track applications
* View earnings
* Receive reviews
* Communicate with employers

Employer

* Create and edit job listings
* View applicants
* Accept or reject applications
* Manage published jobs
* Communicate with workers
* Confirm job completion
* Leave reviews

Include functional registration, login and logout.
Store passwords securely using an established password-hashing library with unique salts. Never store plaintext passwords.
8. Messaging system
Build a messaging interface with:

* Conversation list
* Chat bubbles
* Message timestamps
* Unread indicators
* Conversation search
* Job-related conversations
* Persistent message history

For the initial local MVP, allow messaging between demonstration accounts stored in the local database. Structure the system so real-time network messaging can be added later.
9. Application workflow
Implement the following complete workflow:

1. Employer publishes a job.
2. Worker applies for the job.
3. Employer reviews the application.
4. Employer accepts or rejects the application.
5. Job is marked as in progress.
6. Employer confirms completion.
7. Both users can leave a review.

Every action must update the database and relevant interface components.
10. Database
Use SQLite with properly structured tables for:

* Users
* Profiles
* Jobs
* Applications
* Messages
* Conversations
* Reviews
* Saved jobs
* Notifications
* Reports
* Transactions

Implement foreign keys, indexes, prepared SQL statements and database migrations.
All changes must persist after closing and reopening the application.
11. Safety
Since the platform targets young people, include:

* Configurable age restrictions
* Job reporting
* User blocking
* Prohibited job categories
* Privacy settings
* Employer moderation
* Configurable employment eligibility rules

Do not enable real payments or claim that employers are verified unless actual verification infrastructure exists.
12. Demonstration mode
Include at least 30 realistic demonstration jobs located in Prague.
Examples:

* Mathematics tutoring: 350 CZK/hour
* Dog walking: 200 CZK/hour
* Website development: 3,500 CZK
* Event assistant: 250 CZK/hour
* English tutoring: 400 CZK/hour
* Graphic design: 1,500 CZK

Create demonstration worker and employer accounts.
Include an option to switch between demonstration accounts to showcase the complete application workflow.
Clearly label all fictional listings, reviews and earnings as demonstration data.
13. Software architecture
Use a modular architecture with a clear separation between:

* UI components
* Application logic
* Database management
* Authentication
* Job management
* Application management
* Messaging
* User management
* Notification management
* Security
* Utilities

Use modern C++ practices, including:

* RAII
* Smart pointers where appropriate
* Const correctness
* Strongly typed enums
* Qt signals and slots
* Model-view architecture
* Asynchronous operations where necessary
* Proper resource management
* Comprehensive error handling

Avoid memory leaks, unnecessary global variables and excessively large classes.
14. Project structure
Organise the project into:

* src/core/
* src/database/
* src/models/
* src/services/
* src/controllers/
* src/utils/
* qml/pages/
* qml/components/
* qml/themes/
* assets/icons/
* assets/fonts/
* tests/
* CMakeLists.txt
* README.md

15. Quality requirements

* Every visible button must have a working function.
* No placeholder pages.
* No unnecessary hardcoded interface elements.
* Include loading, empty and error states.
* Ensure smooth navigation.
* Validate all user input.
* Maintain consistent styling.
* Test database operations.
* Test registration and authentication.
* Test the complete job application workflow.
* Ensure the application compiles without errors.
* Optimise startup time and memory usage.

16. Execution instructions
Act as a senior C++ software engineer, software architect and professional UI/UX designer.
You have permission to create and modify project files within the project directory.
Do not just provide code snippets or explain the implementation. Build the actual application.
First, inspect the existing project and available development tools. Then:

1. Establish the project architecture.
2. Configure CMake and Qt.
3. Implement the database.
4. Create the visual design system.
5. Build the main application window.
6. Implement all pages and navigation.
7. Implement authentication and business logic.
8. Connect the interface to the database.
9. Populate demonstration data.
10. Compile and test the application.
11. Fix all discovered errors.
12. Polish the interface.
13. Create installation and build instructions.

Continue autonomously without stopping after each stage. Only request clarification when an essential dependency or permission is missing.
Do not sacrifice functionality for appearance or appearance for functionality.
The final product must be a visually impressive, functional and maintainable C++ application suitable for a startup presentation or business demonstration.