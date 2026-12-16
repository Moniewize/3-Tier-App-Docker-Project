from flask import Flask, jsonify, request, render_template
from flask_cors import CORS
from flask_sqlalchemy import SQLAlchemy
import os
from dotenv import load_dotenv
from sqlalchemy import text

# Load environment variables from .env file
load_dotenv()

app = Flask(__name__)
CORS(app)

# Database configuration from environment
DB_USER = os.getenv('DB_USER', 'postgres')
DB_PASSWORD = os.environ['DB_PASSWORD']
DB_HOST = os.getenv('DB_HOST', 'db')
DB_NAME = os.getenv('DB_NAME', 'tododb')

# Version of this build. The Dockerfile sets it from the image tag.
APP_VERSION = os.getenv('APP_VERSION', 'dev')

app.config['SQLALCHEMY_DATABASE_URI'] = f'postgresql+psycopg2://{DB_USER}:{DB_PASSWORD}@{DB_HOST}/{DB_NAME}'
app.config['SQLALCHEMY_TRACK_MODIFICATIONS'] = False

db = SQLAlchemy(app)

# Todo model
class Todo(db.Model):
    __tablename__ = 'todos'
    id = db.Column(db.Integer, primary_key=True)
    task = db.Column(db.String(200), nullable=False)

    def to_dict(self):
        return {"id": self.id, "task": self.task}

# Serve the frontend
@app.route('/')
def home():
    return render_template('index.html')

# Which version is running? Answers without touching the database.
@app.route('/api/version', methods=['GET'])
def version():
    return jsonify({"version": APP_VERSION})

# Is the application able to do its job? Checks the database too.
@app.route('/api/health', methods=['GET'])
def health():
    try:
        db.session.execute(text('SELECT 1'))
        return jsonify({"status": "ok", "database": "ok", "version": APP_VERSION}), 200
    except Exception:
        db.session.rollback()
        return jsonify({"status": "unhealthy", "database": "unreachable", "version": APP_VERSION}), 503

# API to get all todos
@app.route('/api/todos', methods=['GET'])
def get_todos():
    todos = Todo.query.all()
    return jsonify([todo.to_dict() for todo in todos])

# API to add a new todo
@app.route('/api/todos', methods=['POST'])
def add_todo():
    data = request.get_json()
    if not data or 'task' not in data or not data['task'].strip():
        return jsonify({"error": "Task content is required"}), 400

    new_todo = Todo(task=data['task'].strip())
    db.session.add(new_todo)
    db.session.commit()
    return jsonify(new_todo.to_dict()), 201

# API to delete a todo
@app.route('/api/todos/<int:todo_id>', methods=['DELETE'])
def delete_todo(todo_id):
    todo = Todo.query.get(todo_id)
    if not todo:
        return jsonify({"error": "Todo not found"}), 404

    db.session.delete(todo)
    db.session.commit()
    return '', 204

with app.app_context():
    db.create_all()

if __name__ == '__main__':
    app.run(host='0.0.0.0', port=5000, debug=False)
